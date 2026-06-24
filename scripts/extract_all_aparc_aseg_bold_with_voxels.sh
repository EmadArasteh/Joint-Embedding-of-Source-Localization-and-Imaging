#!/usr/bin/env bash
# Extract voxel-wise and mean BOLD time series for all atlas labels present in each run-specific
# aparc+aseg atlas already transformed into functional space.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

FULL_ROI_RESULTS_ROOT="${FULL_ROI_RESULTS_ROOT:-$RESULTS_ROOT/bold_timeseries_all_rois}"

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

resolve_lut_path() {
  if [[ -n "${FREESURFER_COLOR_LUT:-}" && -f "${FREESURFER_COLOR_LUT}" ]]; then
    printf '%s\n' "${FREESURFER_COLOR_LUT}"
    return 0
  fi

  if [[ -n "${FREESURFER_HOME:-}" && -f "${FREESURFER_HOME}/FreeSurferColorLUT.txt" ]]; then
    printf '%s\n' "${FREESURFER_HOME}/FreeSurferColorLUT.txt"
    return 0
  fi

  return 1
}

write_full_roi_config() {
  local atlas_path="$1"
  local lut_path="$2"
  local output_path="$3"

  python3 - "$atlas_path" "$lut_path" "$output_path" <<'PY'
import json
import sys
from pathlib import Path

import nibabel as nib
import numpy as np

atlas_path = Path(sys.argv[1])
lut_path = Path(sys.argv[2])
output_path = Path(sys.argv[3])

label_lookup = {}
with lut_path.open("r", encoding="utf-8") as handle:
    for raw_line in handle:
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 2:
            continue
        try:
            label_id = int(parts[0])
        except ValueError:
            continue
        label_lookup[label_id] = parts[1]

atlas_img = nib.load(str(atlas_path))
atlas_data = np.rint(np.asarray(atlas_img.dataobj)).astype(np.int32)
present_labels = sorted(int(label) for label in np.unique(atlas_data) if int(label) > 0)

rois = []
missing_labels = []
for label_id in present_labels:
    label_name = label_lookup.get(label_id)
    if label_name is None:
        missing_labels.append(label_id)
        continue
    rois.append(
        {
            "roi_name": label_name,
            "freesurfer_label_name": label_name,
        }
    )

if not rois:
    raise SystemExit(f"No non-zero atlas labels with LUT names were found in {atlas_path}")

payload = {
    "project_root": str(atlas_path.parents[5]),
    "atlas_name": "All aparc+aseg labels present in run-specific functional-space atlas",
    "atlas_source": str(atlas_path),
    "lut_path": str(lut_path),
    "missing_lut_label_ids": missing_labels,
    "rois": rois,
}

output_path.parent.mkdir(parents=True, exist_ok=True)
rendered = json.dumps(payload, indent=2) + "\n"
if output_path.exists() and output_path.read_text(encoding="utf-8") == rendered:
    raise SystemExit(0)

output_path.write_text(rendered, encoding="utf-8")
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
    --save-npy)
      save_npy=1
      shift
      ;;
    *)
      die "Unknown argument for extract_all_aparc_aseg_bold_with_voxels.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_python_stack
initialize_freesurfer_tools
command -v python3 >/dev/null 2>&1 || die "python3 is not available on PATH"

lut_path="$(resolve_lut_path)" || die "Could not locate FreeSurferColorLUT.txt"
mkdir -p "$FULL_ROI_RESULTS_ROOT"

manifest="$QC_ROOT/aparc_aseg_full_roi_bold_extraction.tsv"
tmp_manifest="$(mktemp)"
printf 'subject\tsession\trun\tatlas_in_func\tbold_4d\tconfig_json\toutput_dir\tstatus\n' > "$tmp_manifest"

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
      output_dir="$FULL_ROI_RESULTS_ROOT/$subject/$session/$run_name"
      config_json="$output_dir/roi_config_all_labels.json"
      timeseries_csv="$output_dir/roi_mean_timeseries.csv"
      summary_csv="$output_dir/roi_voxel_summary.csv"
      metadata_json="$output_dir/roi_metadata.json"
      voxel_manifest_csv="$output_dir/roi_voxel_file_manifest.csv"

      qc_status=""
      if qc_status="$(lookup_qc_status "$subject" "$session" "$run_name" 2>/dev/null)"; then
        if [[ "$qc_status" == "FAIL" ]]; then
          log "Skipping $subject $session $run_name because QC marked the transformed atlas as FAIL."
          printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$config_json" "$output_dir" "qc_failed" >> "$tmp_manifest"
          had_error=1
          continue
        fi
      fi

      if [[ ! -f "$atlas_in_func" ]]; then
        log "Skipping $subject $session $run_name because the transformed atlas does not exist."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$config_json" "$output_dir" "missing_transformed_atlas" >> "$tmp_manifest"
        had_error=1
        continue
      fi

      mkdir -p "$output_dir"

      if ! write_full_roi_config "$atlas_in_func" "$lut_path" "$config_json"; then
        log "Failed to generate full ROI config for $subject $session $run_name"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$config_json" "$output_dir" "failed_config_generation" >> "$tmp_manifest"
        had_error=1
        continue
      fi

      dependency_paths=("$atlas_in_func" "$func_file" "$config_json" "$SCRIPT_DIR/extract_dk_roi_bold.py" "$lut_path")
      if is_up_to_date "$timeseries_csv" "${dependency_paths[@]}" \
        && is_up_to_date "$summary_csv" "${dependency_paths[@]}" \
        && is_up_to_date "$metadata_json" "${dependency_paths[@]}" \
        && is_up_to_date "$voxel_manifest_csv" "${dependency_paths[@]}"; then
        log "Skipping full-ROI BOLD extraction for $subject $session $run_name because outputs are current."
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$config_json" "$output_dir" "already_current" >> "$tmp_manifest"
        successful_runs=$((successful_runs + 1))
        continue
      fi

      extract_cmd=(
        python3
        "$SCRIPT_DIR/extract_dk_roi_bold.py"
        --atlas "$atlas_in_func"
        --bold "$func_file"
        --config "$config_json"
        --output-dir "$output_dir"
        --subject "$subject"
        --session "$session"
        --run "$run_name"
        --lut "$lut_path"
        --save-voxel-timeseries
      )
      if [[ $save_npy -eq 1 ]]; then
        extract_cmd+=(--save-npy)
      fi

      log "Extracting full atlas ROI voxel-wise BOLD time series for $subject $session $run_name"
      if "${extract_cmd[@]}"; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$config_json" "$output_dir" "success" >> "$tmp_manifest"
        successful_runs=$((successful_runs + 1))
      else
        log "Full ROI extraction failed for $subject $session $run_name"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$subject" "$session" "$run_name" "$atlas_in_func" "$func_file" "$config_json" "$output_dir" "failed" >> "$tmp_manifest"
        had_error=1
      fi
    done < <(list_func_runs "$subject" "$session")
  done < <(session_directories "$subject")
done < <(subject_directories)

mv "$tmp_manifest" "$manifest"

if compgen -G "$FULL_ROI_RESULTS_ROOT/*/*/*/roi_voxel_summary.csv" >/dev/null 2>&1; then
  python3 - "$FULL_ROI_RESULTS_ROOT" <<'PY'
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
[[ $successful_runs -gt 0 ]] || die "No full-ROI extraction outputs were created or already available for the requested runs. See $manifest"

if [[ $had_error -ne 0 ]]; then
  log "Full atlas ROI voxel-wise extraction finished with warnings. Failed or QC-rejected runs were skipped. See $manifest"
else
  log "Full atlas ROI voxel-wise extraction finished successfully for all requested runs."
fi
