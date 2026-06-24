#!/usr/bin/env bash
# Transform each subject's volumetric DK atlas into run-specific functional space with FSL flirt.
#
# Important:
# FreeSurfer's aparc+aseg.mgz lives in FreeSurfer-conformed space, which can differ from the
# anatomical image used when FSL estimated highres2example_func.mat. To avoid silently assuming
# those spaces are identical, this script first resamples aparc+aseg.mgz into the session T1/highres
# image with mri_vol2vol --regheader.
#
# It then chooses the run target space explicitly:
# 1. if the 4D BOLD image already matches the session 2 mm anatomical space, resample with
#    flirt -usesqform directly into that extraction space
# 2. otherwise, only use highres2example_func.mat when the 4D BOLD geometry actually matches
#    reg/<run>/example_func.nii.gz
# 3. otherwise, fail instead of silently producing an atlas in the wrong space

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
session_filters=()
run_filters=()
skip_qc=0

pick_session_highres_image() {
  local subject="$1"
  local session="$2"
  local candidate

  for candidate in \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w.nii.gz" \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w.nii" \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w_brain.nii.gz" \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w_brain.nii"
  do
    if [[ -f "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  return 1
}

pick_session_anat_2mm_image() {
  local subject="$1"
  local session="$2"
  local candidate

  for candidate in \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w_brain_2mm.nii.gz" \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w_brain_2mm.nii" \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w_2mm.nii.gz" \
    "$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w_2mm.nii"
  do
    if [[ -f "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  return 1
}

detect_run_target_space() {
  local func_file="$1"
  local anat_2mm="$2"
  local example_func="$3"

  python3 - "$func_file" "$anat_2mm" "$example_func" <<'PY'
import sys
from pathlib import Path

import nibabel as nib
import numpy as np

func_file, anat_2mm, example_func = sys.argv[1:]

func_img = nib.load(func_file)
func_shape = func_img.shape[:3]
func_affine = func_img.affine

def matches(path_str: str) -> bool:
    if not path_str or path_str == "MISSING":
        return False
    path = Path(path_str)
    if not path.exists():
        return False
    img = nib.load(str(path))
    return img.shape[:3] == func_shape and np.allclose(img.affine, func_affine, atol=1e-3)

if matches(anat_2mm):
    print("anat_2mm")
elif matches(example_func):
    print("example_func")
else:
    print("unknown")
PY
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subject)
      subject_filters+=("$2")
      shift 2
      ;;
    --session)
      session_filters+=("$2")
      shift 2
      ;;
    --run)
      run_filters+=("$2")
      shift 2
      ;;
    --skip-qc)
      skip_qc=1
      shift
      ;;
    *)
      die "Unknown argument for transform_dk_to_func_space.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_python_stack
initialize_fsl_tools
initialize_freesurfer_tools
initialize_freesurfer_env
command -v flirt >/dev/null 2>&1 || die "flirt is not available on PATH"
command -v mri_vol2vol >/dev/null 2>&1 || die "mri_vol2vol is required to resample the FreeSurfer atlas into session anatomical space"
command -v python3 >/dev/null 2>&1 || die "python3 is required to detect the real run target space"

manifest="$QC_ROOT/dk_atlas_func_transform.tsv"
tmp_manifest="$(mktemp)"
printf 'subject\tsession\trun\tfunc_4d\tanat_highres\tanat_2mm\tatlas_mgz\tatlas_highres_native\trun_space_ref\ttransform_support\ttransform_strategy\tatlas_out\tstatus\n' > "$tmp_manifest"

had_error=0
processed_run=0
successful_runs=0

while IFS= read -r subject_path; do
  subject="$(basename "$subject_path")"
  subject_selected "$subject" "${subject_filters[@]}" || continue
  atlas_mgz="$SUBJECTS_DIR/$subject/mri/aparc+aseg.mgz"

  while IFS= read -r session_path; do
    session="$(basename "$session_path")"
    session_selected "$session" "${session_filters[@]}" || continue
    anat_highres="$(pick_session_highres_image "$subject" "$session" || true)"
    anat_2mm="$(pick_session_anat_2mm_image "$subject" "$session" || true)"
    atlas_highres_native_dir="$DK_ATLAS_HIGHRES_ROOT/$subject/$session"
    atlas_highres_native="$atlas_highres_native_dir/aparc+aseg_in_highres.nii.gz"

    while IFS= read -r func_file; do
      [[ -n "$func_file" ]] || continue
      run_name="$(strip_nii_extension "$func_file")"
      run_selected "$run_name" "${run_filters[@]}" || continue
      processed_run=1

      reg_run_name="$(derive_reg_run_name "$run_name")"
      reg_dir="$session_path/reg/$reg_run_name"
      ref_example_func="$reg_dir/example_func.nii.gz"
      transform_mat="$reg_dir/highres2example_func.mat"
      atlas_out_dir="$DK_ATLAS_FUNC_ROOT/$subject/$session/$run_name"
      atlas_out="$atlas_out_dir/aparc+aseg_in_func.nii.gz"
      run_space_ref="MISSING"
      transform_support="MISSING"
      transform_strategy="MISSING"
      status="success"

      if [[ -z "$anat_highres" ]]; then
        status="missing_session_highres"
      elif [[ ! -f "$atlas_mgz" ]]; then
        status="missing_aparc_aseg_mgz"
      fi

      if [[ "$status" != "success" ]]; then
        log "Skipping $subject $session $run_name because required inputs are missing."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$func_file" "$anat_highres" "$anat_2mm" "$atlas_mgz" "$atlas_highres_native" "$run_space_ref" "$transform_support" "$transform_strategy" "$atlas_out" "$status" >> "$tmp_manifest"
        had_error=1
        continue
      fi

      mkdir -p "$atlas_highres_native_dir"
      mkdir -p "$atlas_out_dir"

      if ! is_up_to_date "$atlas_highres_native" "$atlas_mgz" "$anat_highres"; then
        log "Resampling FreeSurfer aparc+aseg into session anatomical space for $subject $session"
        if ! SUBJECTS_DIR="$SUBJECTS_DIR" mri_vol2vol \
          --mov "$atlas_mgz" \
          --targ "$anat_highres" \
          --regheader \
          --nearest \
          --o "$atlas_highres_native"; then
          log "mri_vol2vol failed for $subject $session"
          printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$subject" "$session" "$run_name" "$anat_highres" "$atlas_mgz" "$atlas_highres_native" "$ref_example_func" "$transform_mat" "$transform_strategy" "$atlas_out" "failed_highres_resample" >> "$tmp_manifest"
          had_error=1
          continue
        fi
      fi

      target_space_mode="$(detect_run_target_space "$func_file" "${anat_2mm:-MISSING}" "$ref_example_func")"
      case "$target_space_mode" in
        anat_2mm)
          if [[ -z "$anat_2mm" ]]; then
            status="missing_session_anat_2mm"
          else
            run_space_ref="$anat_2mm"
            transform_support="usesqform_header_resample"
            transform_strategy="mri_vol2vol_regheader_then_usesqform_to_bold_space"
          fi
          ;;
        example_func)
          if [[ ! -f "$ref_example_func" ]]; then
            status="missing_example_func"
          elif [[ ! -f "$transform_mat" ]]; then
            status="missing_highres2example_func"
          else
            run_space_ref="$ref_example_func"
            transform_support="$transform_mat"
            transform_strategy="mri_vol2vol_regheader_then_highres2example_func"
          fi
          ;;
        *)
          status="unrecognized_func_target_space"
          ;;
      esac

      if [[ "$status" != "success" ]]; then
        log "Skipping $subject $session $run_name because the 4D BOLD target space could not be matched safely."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$func_file" "$anat_highres" "$anat_2mm" "$atlas_mgz" "$atlas_highres_native" "$run_space_ref" "$transform_support" "$transform_strategy" "$atlas_out" "$status" >> "$tmp_manifest"
        had_error=1
        continue
      fi

      if is_up_to_date "$atlas_out" "$atlas_highres_native" "$run_space_ref" "$func_file"; then
        log "Skipping atlas transform for $subject $session $run_name because output is current."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$func_file" "$anat_highres" "$anat_2mm" "$atlas_mgz" "$atlas_highres_native" "$run_space_ref" "$transform_support" "$transform_strategy" "$atlas_out" "already_current" >> "$tmp_manifest"
        successful_runs=$((successful_runs + 1))
        continue
      fi

      log "Transforming DK atlas into extraction space for $subject $session $run_name using $transform_strategy"
      if [[ "$target_space_mode" == "anat_2mm" ]]; then
        transform_cmd=(
          flirt
          -in "$atlas_highres_native"
          -ref "$run_space_ref"
          -applyxfm
          -usesqform
          -interp nearestneighbour
          -out "$atlas_out"
        )
      else
        transform_cmd=(
          flirt
          -in "$atlas_highres_native"
          -ref "$run_space_ref"
          -applyxfm
          -init "$transform_mat"
          -interp nearestneighbour
          -out "$atlas_out"
        )
      fi

      if "${transform_cmd[@]}"; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$func_file" "$anat_highres" "$anat_2mm" "$atlas_mgz" "$atlas_highres_native" "$run_space_ref" "$transform_support" "$transform_strategy" "$atlas_out" "success" >> "$tmp_manifest"
        successful_runs=$((successful_runs + 1))
      else
        log "flirt failed for $subject $session $run_name"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$func_file" "$anat_highres" "$anat_2mm" "$atlas_mgz" "$atlas_highres_native" "$run_space_ref" "$transform_support" "$transform_strategy" "$atlas_out" "failed" >> "$tmp_manifest"
        had_error=1
      fi
    done < <(list_func_runs "$subject" "$session")
  done < <(session_directories "$subject")
done < <(subject_directories)

mv "$tmp_manifest" "$manifest"

if [[ $skip_qc -eq 0 ]]; then
  qc_args=()
  for subject in "${subject_filters[@]}"; do
    qc_args+=(--subject "$subject")
  done
  for session in "${session_filters[@]}"; do
    qc_args+=(--session "$session")
  done
  for run_name in "${run_filters[@]}"; do
    qc_args+=(--run "$run_name")
  done

  if ! "$SCRIPT_DIR/qc_dk_alignment.sh" "${qc_args[@]}"; then
    had_error=1
  fi
fi

[[ $processed_run -eq 1 ]] || die "No matching runs were found under $FMRI_ROOT"
[[ $successful_runs -gt 0 ]] || die "No atlas transforms completed successfully for the requested runs. See $manifest and $QC_ROOT"

if [[ $had_error -ne 0 ]]; then
  log "Functional-space atlas transforms finished with warnings. Failed runs were recorded and skipped. See $manifest and $QC_ROOT"
else
  log "Functional-space atlas transforms finished successfully for all requested runs."
fi
