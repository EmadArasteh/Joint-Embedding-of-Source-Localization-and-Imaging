#!/usr/bin/env bash
# Extract per-run DK ROI mean BOLD time series and per-voxel ROI time series.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
session_filters=()
run_filters=()
save_npy=0

lookup_qc_status() {
  local subject="$1"
  local session="$2"
  local run_name="$3"
  local qc_manifest="$QC_ROOT/dk_alignment_qc.tsv"

  [[ -f "$qc_manifest" ]] || return 1

  awk -F '\t' -v subject="$subject" -v session="$session" -v run_name="$run_name" '
    NR > 1 && $1 == subject && $2 == session && $3 == run_name {
      print $10
      found = 1
      exit
    }
    END {
      if (!found) {
        exit 1
      }
    }
  ' "$qc_manifest"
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
    --save-npy)
      save_npy=1
      shift
      ;;
    *)
      die "Unknown argument for extract_all_dk_roi_bold_with_voxels.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_python_stack
initialize_freesurfer_tools
[[ -f "$ROI_CONFIG" ]] || die "ROI config file does not exist: $ROI_CONFIG"
command -v python3 >/dev/null 2>&1 || die "python3 is not available on PATH"

lut_args=()
if [[ -n "${FREESURFER_HOME:-}" && -f "${FREESURFER_HOME}/FreeSurferColorLUT.txt" ]]; then
  lut_args=(--lut "${FREESURFER_HOME}/FreeSurferColorLUT.txt")
fi

manifest="$QC_ROOT/dk_bold_extraction_with_voxels.tsv"
tmp_manifest="$(mktemp)"
printf 'subject\tsession\trun\tatlas_in_func\tbold_4d\toutput_dir\tstatus\n' > "$tmp_manifest"

had_error=0
processed_run=0
successful_runs=0

while IFS= read -r subject_path; do
  subject="$(basename "$subject_path")"
  subject_selected "$subject" "${subject_filters[@]}" || continue

  while IFS= read -r session_path; do
    session="$(basename "$session_path")"
    session_selected "$session" "${session_filters[@]}" || continue

    while IFS= read -r func_file; do
      [[ -n "$func_file" ]] || continue
      run_name="$(strip_nii_extension "$func_file")"
      run_selected "$run_name" "${run_filters[@]}" || continue
      processed_run=1

      atlas_in_func="$DK_ATLAS_FUNC_ROOT/$subject/$session/$run_name/aparc+aseg_in_func.nii.gz"
      output_dir="$BOLD_RESULTS_ROOT/$subject/$session/$run_name"
      timeseries_csv="$output_dir/roi_mean_timeseries.csv"
      summary_csv="$output_dir/roi_voxel_summary.csv"
      metadata_json="$output_dir/roi_metadata.json"
      voxel_manifest_csv="$output_dir/roi_voxel_file_manifest.csv"

      qc_status=""
      if qc_status="$(lookup_qc_status "$subject" "$session" "$run_name" 2>/dev/null)"; then
        if [[ "$qc_status" == "FAIL" ]]; then
          log "Skipping $subject $session $run_name because QC marked the transformed atlas as FAIL."
          printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$output_dir" "qc_failed" >> "$tmp_manifest"
          had_error=1
          continue
        fi
      fi

      if [[ ! -f "$atlas_in_func" ]]; then
        log "Skipping $subject $session $run_name because the transformed atlas does not exist."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$output_dir" "missing_transformed_atlas" >> "$tmp_manifest"
        had_error=1
        continue
      fi

      mkdir -p "$output_dir"

      dependency_paths=("$atlas_in_func" "$func_file" "$ROI_CONFIG" "$SCRIPT_DIR/extract_dk_roi_bold.py")
      if [[ ${#lut_args[@]} -gt 0 ]]; then
        dependency_paths+=("${lut_args[1]}")
      fi

      if is_up_to_date "$timeseries_csv" "${dependency_paths[@]}" \
        && is_up_to_date "$summary_csv" "${dependency_paths[@]}" \
        && is_up_to_date "$metadata_json" "${dependency_paths[@]}" \
        && is_up_to_date "$voxel_manifest_csv" "${dependency_paths[@]}"; then
        log "Skipping BOLD extraction for $subject $session $run_name because voxel-wise outputs are current."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$output_dir" "already_current" >> "$tmp_manifest"
        successful_runs=$((successful_runs + 1))
        continue
      fi

      extract_cmd=(
        python3
        "$SCRIPT_DIR/extract_dk_roi_bold.py"
        --atlas "$atlas_in_func"
        --bold "$func_file"
        --config "$ROI_CONFIG"
        --output-dir "$output_dir"
        --subject "$subject"
        --session "$session"
        --run "$run_name"
        --save-voxel-timeseries
      )
      if [[ ${#lut_args[@]} -gt 0 ]]; then
        extract_cmd+=("${lut_args[@]}")
      fi
      if [[ $save_npy -eq 1 ]]; then
        extract_cmd+=(--save-npy)
      fi

      log "Extracting ROI mean and voxel-wise BOLD time series for $subject $session $run_name"
      if "${extract_cmd[@]}"; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$output_dir" "success" >> "$tmp_manifest"
        successful_runs=$((successful_runs + 1))
      else
        log "ROI extraction failed for $subject $session $run_name"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$output_dir" "failed" >> "$tmp_manifest"
        had_error=1
      fi
    done < <(list_func_runs "$subject" "$session")
  done < <(session_directories "$subject")
done < <(subject_directories)

mv "$tmp_manifest" "$manifest"

if compgen -G "$BOLD_RESULTS_ROOT/*/*/*/roi_voxel_summary.csv" >/dev/null 2>&1; then
  python3 - "$BOLD_RESULTS_ROOT" <<'PY'
from pathlib import Path
import sys

import pandas as pd

root = Path(sys.argv[1])
summary_files = sorted(root.rglob("roi_voxel_summary.csv"))
if summary_files:
    summary = pd.concat((pd.read_csv(path) for path in summary_files), ignore_index=True)
    summary.to_csv(root / "all_runs_roi_summary.csv", index=False)
PY
fi

[[ $processed_run -eq 1 ]] || die "No matching runs were found under $FMRI_ROOT"
[[ $successful_runs -gt 0 ]] || die "No ROI extraction outputs were created or already available for the requested runs. See $manifest"

if [[ $had_error -ne 0 ]]; then
  log "ROI BOLD extraction with voxel-wise outputs finished with warnings. Failed or QC-rejected runs were skipped. See $manifest"
else
  log "ROI BOLD extraction with voxel-wise outputs finished successfully for all requested runs."
fi
