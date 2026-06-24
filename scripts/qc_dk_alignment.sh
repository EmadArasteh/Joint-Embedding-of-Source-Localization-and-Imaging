#!/usr/bin/env bash
# QC for DK atlas alignment across:
# 1. session anatomical highres space
# 2. transformed functional space
#
# This check is necessary because FreeSurfer's conformed aparc+aseg volume may not be in exactly
# the same native anatomical space that FSL used when estimating highres2example_func.mat.
# The QC report verifies the assumptions being made before ROI extraction proceeds, including the
# final geometry match against the actual 4D BOLD file used for time-series extraction.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
session_filters=()
run_filters=()
skip_overlays=0
strict_warn=0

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

append_report_note() {
  local report_path="$1"
  shift
  printf '%s\n' "$*" >> "$report_path"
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
    --skip-overlays)
      skip_overlays=1
      shift
      ;;
    --strict-warn)
      strict_warn=1
      shift
      ;;
    *)
      die "Unknown argument for qc_dk_alignment.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_python_stack
initialize_fsl_tools
command -v python3 >/dev/null 2>&1 || die "python3 is required for QC"

manifest="$QC_ROOT/dk_alignment_qc.tsv"
tmp_manifest="$(mktemp)"
printf 'subject\tsession\trun\tanat_highres\tanat_2mm\tbold_4d\texample_func\tatlas_highres_native\tatlas_func\tstatus\ttarget_relation\thighres_geom_ok\tfunc_geom_ok\tatlas_highres_nonzero\tatlas_func_nonzero\tatlas_inside_func_ratio\tatlas_unique_labels\tmessage\n' > "$tmp_manifest"

had_fail=0
had_warn=0
processed_run=0
accepted_qc_runs=0

while IFS= read -r subject_path; do
  subject="$(basename "$subject_path")"
  subject_selected "$subject" "${subject_filters[@]}" || continue

  while IFS= read -r session_path; do
    session="$(basename "$session_path")"
    session_selected "$session" "${session_filters[@]}" || continue
    anat_highres="$(pick_session_highres_image "$subject" "$session" || true)"
    anat_2mm="$(pick_session_anat_2mm_image "$subject" "$session" || true)"
    atlas_highres_native="$DK_ATLAS_HIGHRES_ROOT/$subject/$session/aparc+aseg_in_highres.nii.gz"

    while IFS= read -r func_file; do
      [[ -n "$func_file" ]] || continue
      run_name="$(strip_nii_extension "$func_file")"
      run_selected "$run_name" "${run_filters[@]}" || continue
      processed_run=1

      reg_run_name="$(derive_reg_run_name "$run_name")"
      example_func="$session_path/reg/$reg_run_name/example_func.nii.gz"
      bold_4d="$func_file"
      atlas_func="$DK_ATLAS_FUNC_ROOT/$subject/$session/$run_name/aparc+aseg_in_func.nii.gz"
      qc_dir="$QC_ROOT/$subject/$session/$run_name"
      report_path="$qc_dir/dk_alignment_qc.txt"
      highres_overlay_png="$qc_dir/highres_atlas_overlay.png"
      func_overlay_png="$qc_dir/func_atlas_overlay.png"
      bold_ref_3d="$qc_dir/bold_reference_3d.nii.gz"

      mkdir -p "$qc_dir"

      if [[ -z "$anat_highres" || ! -f "$anat_highres" || ! -f "$bold_4d" || ! -f "$atlas_highres_native" || ! -f "$atlas_func" ]]; then
        {
          printf 'QC STATUS: FAIL\n'
          printf 'Subject: %s\n' "$subject"
          printf 'Session: %s\n' "$session"
          printf 'Run: %s\n' "$run_name"
          printf 'Reason: Missing one or more required QC inputs.\n'
          printf 'Anatomical highres: %s\n' "${anat_highres:-MISSING}"
          printf 'Anatomical 2 mm reference: %s\n' "${anat_2mm:-MISSING}"
          printf '4D BOLD extraction target: %s\n' "$bold_4d"
          printf 'Example functional image: %s\n' "${example_func:-MISSING}"
          printf 'Atlas in highres space: %s\n' "$atlas_highres_native"
          printf 'Atlas in functional space: %s\n' "$atlas_func"
        } > "$report_path"

        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "${anat_highres:-MISSING}" "${anat_2mm:-MISSING}" "$bold_4d" "${example_func:-MISSING}" "$atlas_highres_native" "$atlas_func" "FAIL" "missing" "0" "0" "0" "0" "0" "0" "missing_qc_inputs" >> "$tmp_manifest"
        had_fail=1
        continue
      fi

      python_output="$(
        python3 - "$subject" "$session" "$run_name" "$anat_highres" "${anat_2mm:-MISSING}" "$bold_4d" "${example_func:-MISSING}" "$atlas_highres_native" "$atlas_func" "$report_path" <<'PY'
import sys
from pathlib import Path

import nibabel as nib
import numpy as np

subject, session, run_name, anat_path, anat_2mm_path, bold_4d_path, example_func_path, atlas_highres_path, atlas_func_path, report_path = sys.argv[1:]

anat_img = nib.load(anat_path)
bold_img = nib.load(bold_4d_path)
atlas_highres_img = nib.load(atlas_highres_path)
atlas_func_img = nib.load(atlas_func_path)

anat_data = np.asarray(anat_img.dataobj)
bold_data = np.asarray(bold_img.dataobj)
atlas_highres = np.rint(np.asarray(atlas_highres_img.dataobj)).astype(np.int32)
atlas_func = np.rint(np.asarray(atlas_func_img.dataobj)).astype(np.int32)

highres_geom_ok = int(
    atlas_highres.shape == anat_data.shape
    and np.allclose(atlas_highres_img.affine, anat_img.affine, atol=1e-3)
)
func_geom_ok = int(
    atlas_func.shape == bold_data.shape[:3]
    and np.allclose(atlas_func_img.affine, bold_img.affine, atol=1e-3)
)

atlas_highres_mask = atlas_highres > 0
atlas_func_mask = atlas_func > 0
bold_mask = np.abs(bold_data[..., 0]) > 1e-6

target_relation = "unknown"
if anat_2mm_path != "MISSING":
    anat_2mm_img = nib.load(anat_2mm_path)
    if (
        anat_2mm_img.shape[:3] == bold_data.shape[:3]
        and np.allclose(anat_2mm_img.affine, bold_img.affine, atol=1e-3)
    ):
        target_relation = "bold_matches_anat_2mm"

if target_relation == "unknown" and example_func_path != "MISSING":
    example_func_img = nib.load(example_func_path)
    if (
        example_func_img.shape[:3] == bold_data.shape[:3]
        and np.allclose(example_func_img.affine, bold_img.affine, atol=1e-3)
    ):
        target_relation = "bold_matches_example_func"

atlas_highres_nonzero = int(atlas_highres_mask.sum())
atlas_func_nonzero = int(atlas_func_mask.sum())
atlas_unique_labels = int(np.unique(atlas_func[atlas_func_mask]).size) if atlas_func_nonzero else 0
atlas_inside_func_ratio = (
    float(np.logical_and(atlas_func_mask, bold_mask).sum()) / float(atlas_func_nonzero)
    if atlas_func_nonzero
    else 0.0
)

status = "PASS"
messages = []

if not highres_geom_ok:
    status = "FAIL"
    messages.append(
        "Session anatomical image and highres-space atlas geometry do not match."
    )
if not func_geom_ok:
    status = "FAIL"
    messages.append(
        "4D BOLD extraction target and transformed atlas geometry do not match."
    )
if atlas_highres_nonzero == 0:
    status = "FAIL"
    messages.append("Highres-space atlas contains no labeled voxels.")
if atlas_func_nonzero == 0:
    status = "FAIL"
    messages.append("Functional-space atlas contains no labeled voxels.")
if atlas_unique_labels == 0:
    status = "FAIL"
    messages.append("Functional-space atlas has no non-zero atlas labels.")

if status != "FAIL":
    if atlas_inside_func_ratio < 0.50:
        status = "FAIL"
        messages.append(
            "Less than 50% of atlas voxels fall inside the non-zero functional field-of-view."
        )
    elif atlas_inside_func_ratio < 0.80:
        status = "WARN"
        messages.append(
            "Atlas voxels only partially overlap the non-zero functional field-of-view; inspect overlays."
        )

    if atlas_unique_labels < 5:
        if status == "PASS":
            status = "WARN"
        messages.append(
            "Very few atlas labels survived the transform; inspect overlays for possible mismatch or limited coverage."
        )

if not messages:
    messages.append("Highres and functional atlas geometry checks passed.")

report_lines = [
    f"QC STATUS: {status}",
    f"Subject: {subject}",
    f"Session: {session}",
    f"Run: {run_name}",
    "",
    "Purpose:",
    "Check that the session-native DK atlas matches the anatomical highres image and that the transformed atlas matches the actual 4D BOLD extraction target before ROI extraction.",
    "",
    "Inputs:",
    f"Anatomical highres: {anat_path}",
    f"Anatomical 2 mm reference: {anat_2mm_path}",
    f"4D BOLD extraction target: {bold_4d_path}",
    f"Example functional image: {example_func_path}",
    f"Atlas in highres space: {atlas_highres_path}",
    f"Atlas in functional space: {atlas_func_path}",
    "",
    "Metrics:",
    f"Target-space relation: {target_relation}",
    f"Highres geometry match: {highres_geom_ok}",
    f"Functional geometry match: {func_geom_ok}",
    f"Highres atlas labeled voxels: {atlas_highres_nonzero}",
    f"Functional atlas labeled voxels: {atlas_func_nonzero}",
    f"Functional atlas unique labels: {atlas_unique_labels}",
    f"Atlas voxels inside non-zero functional field-of-view ratio: {atlas_inside_func_ratio:.4f}",
    "",
    "Interpretation:",
]
report_lines.extend(f"- {message}" for message in messages)

Path(report_path).write_text("\n".join(report_lines) + "\n", encoding="utf-8")

message = " | ".join(messages).replace("\t", " ").replace("\n", " ")
print(
    "\t".join(
        [
            status,
            target_relation,
            str(highres_geom_ok),
            str(func_geom_ok),
            str(atlas_highres_nonzero),
            str(atlas_func_nonzero),
            f"{atlas_inside_func_ratio:.6f}",
            str(atlas_unique_labels),
            message,
        ]
    )
)
PY
      )"

      IFS=$'\t' read -r status target_relation highres_geom_ok func_geom_ok atlas_highres_nonzero atlas_func_nonzero atlas_inside_func_ratio atlas_unique_labels message <<< "$python_output"

      overlay_note="Overlay generation skipped."
      if [[ $skip_overlays -eq 0 ]]; then
        if command -v fslmaths >/dev/null 2>&1 && command -v slicer >/dev/null 2>&1; then
          highres_mask="$qc_dir/aparc+aseg_in_highres_mask.nii.gz"
          func_mask="$qc_dir/aparc+aseg_in_func_mask.nii.gz"
          if fslmaths "$atlas_highres_native" -bin "$highres_mask" >/dev/null 2>&1 \
            && fslroi "$bold_4d" "$bold_ref_3d" 0 1 >/dev/null 2>&1 \
            && slicer "$anat_highres" "$highres_mask" -a "$highres_overlay_png" >/dev/null 2>&1 \
            && fslmaths "$atlas_func" -bin "$func_mask" >/dev/null 2>&1 \
            && slicer "$bold_ref_3d" "$func_mask" -a "$func_overlay_png" >/dev/null 2>&1; then
            overlay_note="Overlay PNGs generated successfully."
          else
            overlay_note="Overlay generation attempted but failed; inspect command-line environment."
          fi
        else
          overlay_note="Overlay generation skipped because FSL slicer/fslmaths is unavailable."
        fi
      fi

      append_report_note "$report_path" ""
      append_report_note "$report_path" "Overlay outputs:"
      append_report_note "$report_path" "- $overlay_note"
      append_report_note "$report_path" "- Highres overlay: $highres_overlay_png"
      append_report_note "$report_path" "- Functional overlay: $func_overlay_png"

      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$subject" "$session" "$run_name" "$anat_highres" "${anat_2mm:-MISSING}" "$bold_4d" "${example_func:-MISSING}" "$atlas_highres_native" "$atlas_func" "$status" "$target_relation" "$highres_geom_ok" "$func_geom_ok" "$atlas_highres_nonzero" "$atlas_func_nonzero" "$atlas_inside_func_ratio" "$atlas_unique_labels" "$message" >> "$tmp_manifest"

      if [[ "$status" == "FAIL" ]]; then
        had_fail=1
      elif [[ "$status" == "WARN" ]]; then
        had_warn=1
        accepted_qc_runs=$((accepted_qc_runs + 1))
      else
        accepted_qc_runs=$((accepted_qc_runs + 1))
      fi
    done < <(list_func_runs "$subject" "$session")
  done < <(session_directories "$subject")
done < <(subject_directories)

mv "$tmp_manifest" "$manifest"

[[ $processed_run -eq 1 ]] || die "No matching runs were found under $FMRI_ROOT"
[[ $accepted_qc_runs -gt 0 ]] || die "All requested QC checks failed. See $manifest and per-run reports under $QC_ROOT"

if [[ $strict_warn -eq 1 && $had_warn -eq 1 ]]; then
  die "One or more QC checks produced warnings and --strict-warn was requested. See $manifest"
fi

if [[ $had_fail -ne 0 ]]; then
  log "Alignment QC finished with warnings. Failed runs were recorded and should be skipped downstream. See $manifest"
else
  log "Alignment QC finished successfully."
fi
