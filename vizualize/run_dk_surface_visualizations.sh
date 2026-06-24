#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYTHON_SCRIPT="${SCRIPT_DIR}/render_dk_roi_surface_views.py"

ROI_ROOT="/scratch/earasteh/Source_Localization/results/bold_timeseries"
SUBJECTS_DIR="/scratch/earasteh/Source_Localization/results/freesurfer_subjects"
OUTPUT_ROOT="${SCRIPT_DIR}"
PYTHON_BIN="${PYTHON_BIN:-python3}"
SURFACE="inflated"
GIF_STEP_DEGREES=10
KEEP_TEMP=0
FORCE=0
CLEAN_EXISTING=0
DRY_RUN=0
MANIFEST_PATH=""
SUBJECT_FILTER=""
SESSION_FILTER=""
RUN_FILTER=""

declare -a MODES=(selected full_dk selected_on_full_dk)
declare -a REQUESTED_SUMMARIES=()

usage() {
  cat <<'EOF'
Usage:
  run_dk_surface_visualizations.sh [options]

Recommended behavior:
  - If you do not pass --roi-summary, the script discovers every
    roi_voxel_summary.csv under results/bold_timeseries and renders all three
    presentation figures for each run:
      selected
      full_dk
      selected_on_full_dk

Options:
  --roi-summary PATH         Render one specific roi_voxel_summary.csv.
                             Repeatable.
  --roi-root DIR             Root used when discovering summaries.
  --subject PATTERN          Shell-style subject filter for discovery mode.
  --session PATTERN          Shell-style session filter for discovery mode.
  --run-pattern PATTERN      Shell-style run directory filter for discovery mode.
  --modes LIST               Comma-separated list or 'all'.
                             Example: selected,full_dk
  --surface NAME             FreeSurfer surface to render. Default: inflated
  --gif-step-degrees N       GIF rotation step. Must divide 360. Default: 10
  --subjects-dir DIR         FreeSurfer SUBJECTS_DIR root.
  --output-root DIR          Root directory for visualization outputs.
  --manifest PATH            TSV summary file of generated outputs.
  --python BIN               Python interpreter to use. Default: python3
  --keep-temp                Keep temporary frame directories.
  --force                    Re-render even if metadata.json already exists.
  --clean-existing           Remove an existing mode output directory before rerendering.
  --dry-run                  Print commands without running them.
  --help                     Show this message.

Examples:
  bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
    --roi-summary /scratch/earasteh/Source_Localization/results/bold_timeseries/sub-pd001/ses-1/sub-pd001_ses-1_run-1_task-mv_bold_corrected_smoothed_reg_2mm/roi_voxel_summary.csv

  bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
    --subject 'sub-pd00*' \
    --session 'ses-1' \
    --modes all

  bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
    --roi-root /scratch/earasteh/Source_Localization/results/bold_timeseries \
    --run-pattern '*task-mv*' \
    --modes selected_on_full_dk,full_dk \
    --gif-step-degrees 12
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

sanitize() {
  local value sanitized
  value="$1"
  sanitized="$(printf '%s' "$value" | sed -E 's/[^A-Za-z0-9._-]+/_/g; s/^_+//; s/_+$//')"
  if [[ -z "$sanitized" ]]; then
    printf 'item'
  else
    printf '%s' "$sanitized"
  fi
}

set_modes_from_list() {
  local raw mode
  raw="$1"
  if [[ "$raw" == "all" ]]; then
    MODES=(selected full_dk selected_on_full_dk)
    return
  fi

  IFS=',' read -r -a MODES <<< "$raw"
  [[ ${#MODES[@]} -gt 0 ]] || die "--modes must not be empty"
  for mode in "${MODES[@]}"; do
    case "$mode" in
      selected|full_dk|selected_on_full_dk) ;;
      *) die "Unsupported mode in --modes: $mode" ;;
    esac
  done
}

summary_subject() {
  basename "$(dirname "$(dirname "$(dirname "$1")")")"
}

summary_session() {
  basename "$(dirname "$(dirname "$1")")"
}

summary_run_name() {
  basename "$(dirname "$1")"
}

summary_matches_filters() {
  local summary subject session run_name
  summary="$1"
  subject="$(summary_subject "$summary")"
  session="$(summary_session "$summary")"
  run_name="$(summary_run_name "$summary")"

  if [[ -n "$SUBJECT_FILTER" && ! "$subject" == $SUBJECT_FILTER ]]; then
    return 1
  fi
  if [[ -n "$SESSION_FILTER" && ! "$session" == $SESSION_FILTER ]]; then
    return 1
  fi
  if [[ -n "$RUN_FILTER" && ! "$run_name" == $RUN_FILTER ]]; then
    return 1
  fi
  return 0
}

append_manifest_row() {
  local status subject session run_name roi_summary mode output_dir
  status="$1"
  subject="$2"
  session="$3"
  run_name="$4"
  roi_summary="$5"
  mode="$6"
  output_dir="$7"

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$status" \
    "$subject" \
    "$session" \
    "$run_name" \
    "$mode" \
    "$roi_summary" \
    "$output_dir" \
    "${output_dir}/contact_sheet.png" \
    "${output_dir}/gif/bihemisphere_rotation.gif" \
    "${output_dir}/roi_legend.png" \
    "${output_dir}/metadata.json" \
    >> "$MANIFEST_PATH"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --roi-summary)
      [[ $# -ge 2 ]] || die "Missing value after --roi-summary"
      REQUESTED_SUMMARIES+=("$2")
      shift 2
      ;;
    --roi-root)
      [[ $# -ge 2 ]] || die "Missing value after --roi-root"
      ROI_ROOT="$2"
      shift 2
      ;;
    --subject)
      [[ $# -ge 2 ]] || die "Missing value after --subject"
      SUBJECT_FILTER="$2"
      shift 2
      ;;
    --session)
      [[ $# -ge 2 ]] || die "Missing value after --session"
      SESSION_FILTER="$2"
      shift 2
      ;;
    --run-pattern)
      [[ $# -ge 2 ]] || die "Missing value after --run-pattern"
      RUN_FILTER="$2"
      shift 2
      ;;
    --modes)
      [[ $# -ge 2 ]] || die "Missing value after --modes"
      set_modes_from_list "$2"
      shift 2
      ;;
    --surface)
      [[ $# -ge 2 ]] || die "Missing value after --surface"
      SURFACE="$2"
      shift 2
      ;;
    --gif-step-degrees)
      [[ $# -ge 2 ]] || die "Missing value after --gif-step-degrees"
      GIF_STEP_DEGREES="$2"
      shift 2
      ;;
    --subjects-dir)
      [[ $# -ge 2 ]] || die "Missing value after --subjects-dir"
      SUBJECTS_DIR="$2"
      shift 2
      ;;
    --output-root)
      [[ $# -ge 2 ]] || die "Missing value after --output-root"
      OUTPUT_ROOT="$2"
      shift 2
      ;;
    --manifest)
      [[ $# -ge 2 ]] || die "Missing value after --manifest"
      MANIFEST_PATH="$2"
      shift 2
      ;;
    --python)
      [[ $# -ge 2 ]] || die "Missing value after --python"
      PYTHON_BIN="$2"
      shift 2
      ;;
    --keep-temp)
      KEEP_TEMP=1
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --clean-existing)
      CLEAN_EXISTING=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

[[ -f "$PYTHON_SCRIPT" ]] || die "Renderer not found: $PYTHON_SCRIPT"
[[ -d "$SUBJECTS_DIR" ]] || die "FreeSurfer subjects directory not found: $SUBJECTS_DIR"
command -v "$PYTHON_BIN" >/dev/null 2>&1 || die "Python interpreter not found: $PYTHON_BIN"

mkdir -p "$OUTPUT_ROOT"
if [[ -z "$MANIFEST_PATH" ]]; then
  MANIFEST_PATH="${OUTPUT_ROOT}/dk_surface_visualization_manifest.tsv"
fi
mkdir -p "$(dirname "$MANIFEST_PATH")"

declare -a SUMMARIES=()
if [[ ${#REQUESTED_SUMMARIES[@]} -gt 0 ]]; then
  mapfile -t SUMMARIES < <(printf '%s\n' "${REQUESTED_SUMMARIES[@]}" | sort -u)
else
  [[ -d "$ROI_ROOT" ]] || die "ROI discovery root not found: $ROI_ROOT"
  while IFS= read -r summary; do
    summary_matches_filters "$summary" || continue
    SUMMARIES+=("$summary")
  done < <(find "$ROI_ROOT" -type f -name roi_voxel_summary.csv | sort)
fi

[[ ${#SUMMARIES[@]} -gt 0 ]] || die "No roi_voxel_summary.csv files matched the requested inputs."
for summary in "${SUMMARIES[@]}"; do
  [[ -f "$summary" ]] || die "ROI summary not found: $summary"
done

printf 'status\tsubject\tsession\trun_name\tmode\troi_summary\toutput_dir\tcontact_sheet\tgif\tlegend_png\tmetadata_json\n' > "$MANIFEST_PATH"

requested_jobs=0
rendered_jobs=0
skipped_jobs=0
failed_jobs=0

for summary in "${SUMMARIES[@]}"; do
  subject="$(summary_subject "$summary")"
  session="$(summary_session "$summary")"
  run_name="$(summary_run_name "$summary")"
  echo "==> ${subject} | ${session} | ${run_name}"

  for mode in "${MODES[@]}"; do
    requested_jobs=$((requested_jobs + 1))
    output_dir="${OUTPUT_ROOT}/$(sanitize "${run_name}_surface_viz_${mode}")"

    if [[ -d "$output_dir" && $CLEAN_EXISTING -eq 1 ]]; then
      echo "   [${mode}] removing existing output directory: ${output_dir}"
      rm -rf "$output_dir"
    fi

    if [[ -f "${output_dir}/metadata.json" && $FORCE -eq 0 && $DRY_RUN -eq 0 ]]; then
      echo "   [${mode}] skipping existing output: ${output_dir}"
      append_manifest_row "skipped_existing" "$subject" "$session" "$run_name" "$summary" "$mode" "$output_dir"
      skipped_jobs=$((skipped_jobs + 1))
      continue
    fi

    cmd=(
      "$PYTHON_BIN"
      "$PYTHON_SCRIPT"
      "--roi-summary" "$summary"
      "--mode" "$mode"
      "--subjects-dir" "$SUBJECTS_DIR"
      "--output-root" "$OUTPUT_ROOT"
      "--surface" "$SURFACE"
      "--gif-step-degrees" "$GIF_STEP_DEGREES"
    )
    if [[ $KEEP_TEMP -eq 1 ]]; then
      cmd+=("--keep-temp")
    fi

    if [[ $DRY_RUN -eq 1 ]]; then
      printf '   [%s] dry-run:' "$mode"
      printf ' %q' "${cmd[@]}"
      printf '\n'
      append_manifest_row "dry_run" "$subject" "$session" "$run_name" "$summary" "$mode" "$output_dir"
      continue
    fi

    echo "   [${mode}] rendering -> ${output_dir}"
    if "${cmd[@]}"; then
      append_manifest_row "rendered" "$subject" "$session" "$run_name" "$summary" "$mode" "$output_dir"
      rendered_jobs=$((rendered_jobs + 1))
    else
      echo "   [${mode}] failed for ${summary}" >&2
      append_manifest_row "failed" "$subject" "$session" "$run_name" "$summary" "$mode" "$output_dir"
      failed_jobs=$((failed_jobs + 1))
    fi
  done
done

echo
echo "Manifest written to: ${MANIFEST_PATH}"
echo "ROI summaries considered: ${#SUMMARIES[@]}"
echo "Visualization jobs requested: ${requested_jobs}"
echo "Rendered: ${rendered_jobs}"
echo "Skipped existing: ${skipped_jobs}"
echo "Failed: ${failed_jobs}"

if [[ $failed_jobs -ne 0 ]]; then
  exit 1
fi

