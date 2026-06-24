#!/usr/bin/env bash
# Verify external tools, Python packages, ROI config, and expected subject/session/run inputs.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
session_filters=()
run_filters=()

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
    *)
      die "Unknown argument for verify_tools_and_inputs.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_fir_runtime

[[ -d "$FMRI_ROOT" ]] || die "fMRI root directory does not exist: $FMRI_ROOT"
[[ -f "$ROI_CONFIG" ]] || die "ROI config file does not exist: $ROI_CONFIG"

tool_report="$QC_ROOT/tool_check.txt"
package_report="$QC_ROOT/python_package_check.txt"
inventory_report="$QC_ROOT/verify_tools_and_inputs.tsv"
tmp_inventory="$(mktemp)"
missing_tools=0
missing_packages=0
missing_inputs=0
valid_run_count=0
seen_subjects=0

{
  printf 'Required tool check\n'
  printf 'Project root: %s\n' "$PROJECT_ROOT"
  printf 'fMRI root: %s\n' "$FMRI_ROOT"
  printf 'ROI config: %s\n' "$ROI_CONFIG"
} > "$tool_report"

for tool_name in recon-all mri_convert mri_vol2vol flirt fslmaths fslmeants; do
  if command -v "$tool_name" >/dev/null 2>&1; then
    printf 'FOUND\t%s\t%s\n' "$tool_name" "$(command -v "$tool_name")" >> "$tool_report"
  else
    printf 'MISSING\t%s\n' "$tool_name" >> "$tool_report"
    log "Missing required tool: $tool_name"
    missing_tools=$((missing_tools + 1))
  fi
done

if python3 -c 'import nibabel, numpy, pandas' >/dev/null 2>&1; then
  {
    printf 'FOUND\tpython3\n'
    printf 'FOUND\tnibabel\n'
    printf 'FOUND\tnumpy\n'
    printf 'FOUND\tpandas\n'
  } > "$package_report"
else
  {
    printf 'MISSING\tOne or more Python packages: nibabel, numpy, pandas\n'
  } > "$package_report"
  log "Missing one or more Python packages required by extract_dk_roi_bold.py"
  missing_packages=1
fi

if [[ -n "${FREESURFER_HOME:-}" && -f "${FREESURFER_HOME}/FreeSurferColorLUT.txt" ]]; then
  printf 'FOUND\tFreeSurferColorLUT\t%s\n' "${FREESURFER_HOME}/FreeSurferColorLUT.txt" >> "$tool_report"
else
  printf 'WARN\tFreeSurferColorLUT\tSet FREESURFER_HOME before ROI extraction if needed.\n' >> "$tool_report"
fi

if command -v slicer >/dev/null 2>&1; then
  printf 'FOUND\tFSL_slicer\t%s\n' "$(command -v slicer)" >> "$tool_report"
else
  printf 'WARN\tFSL_slicer\tOverlay PNG generation in qc_dk_alignment.sh will be skipped.\n' >> "$tool_report"
fi

printf 'subject\tsession\trun\tselected_t1\tfunc_file\texample_func\thighres2example_func\tstatus\n' > "$tmp_inventory"

while IFS= read -r subject_path; do
  subject="$(basename "$subject_path")"
  subject_selected "$subject" "${subject_filters[@]}" || continue
  seen_subjects=1

  if t1_info="$(pick_t1_for_subject "$subject")"; then
    selected_t1="${t1_info#*|}"
  else
    selected_t1="MISSING"
  fi

  while IFS= read -r session_path; do
    session="$(basename "$session_path")"
    session_selected "$session" "${session_filters[@]}" || continue

    found_run_in_session=0
    while IFS= read -r func_file; do
      [[ -n "$func_file" ]] || continue
      run_name="$(strip_nii_extension "$func_file")"
      run_selected "$run_name" "${run_filters[@]}" || continue
      found_run_in_session=1

      reg_run_name="$(derive_reg_run_name "$run_name")"
      reg_dir="$session_path/reg/$reg_run_name"
      example_func="$reg_dir/example_func.nii.gz"
      highres2example_mat="$reg_dir/highres2example_func.mat"
      status_parts=()

      if [[ "$selected_t1" == "MISSING" ]]; then
        status_parts+=("missing_t1")
      fi
      if [[ ! -f "$example_func" ]]; then
        status_parts+=("missing_example_func")
      fi
      if [[ ! -f "$highres2example_mat" ]]; then
        status_parts+=("missing_highres2example_func")
      fi

      if [[ ${#status_parts[@]} -eq 0 ]]; then
        status="ok"
        valid_run_count=$((valid_run_count + 1))
      else
        status="$(IFS=,; printf '%s' "${status_parts[*]}")"
      fi

      [[ "$status" == "ok" ]] || missing_inputs=1

      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$subject" \
        "$session" \
        "$run_name" \
        "$selected_t1" \
        "$func_file" \
        "$example_func" \
        "$highres2example_mat" \
        "$status" >> "$tmp_inventory"
    done < <(list_func_runs "$subject" "$session")

    if [[ $found_run_in_session -eq 0 ]]; then
      missing_inputs=1
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$subject" \
        "$session" \
        "NA" \
        "$selected_t1" \
        "MISSING" \
        "MISSING" \
        "MISSING" \
        "missing_func_runs" >> "$tmp_inventory"
    fi
  done < <(session_directories "$subject")
done < <(subject_directories)

mv "$tmp_inventory" "$inventory_report"

log "Wrote tool report to $tool_report"
log "Wrote package report to $package_report"
log "Wrote input inventory to $inventory_report"

[[ $seen_subjects -eq 1 ]] || die "No matching subject directories were found under $FMRI_ROOT"
[[ $missing_tools -eq 0 ]] || die "One or more required external tools are missing. See $tool_report"
[[ $missing_packages -eq 0 ]] || die "One or more required Python packages are missing. See $package_report"
[[ $valid_run_count -gt 0 ]] || die "No runnable subject/session/run combinations were found. See $inventory_report"

if [[ $missing_inputs -ne 0 ]]; then
  log "Verification completed with warnings. Some inputs are still missing, but runnable cases remain. See $inventory_report"
else
  log "Verification completed successfully."
fi
