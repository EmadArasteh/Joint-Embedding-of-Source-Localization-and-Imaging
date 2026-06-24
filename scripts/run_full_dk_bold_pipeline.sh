#!/usr/bin/env bash
# Run the full restartable FreeSurfer/FSL DK ROI BOLD pipeline across all requested data.
#
# Submit this script with sbatch on Fir for the FreeSurfer stage. These defaults
# request a modest CPU-only test job; pass --account at submission time if your
# allocation requires it.
#SBATCH --job-name=source_localization_full
#SBATCH --account=def-mmckeown_cpu
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
#SBATCH --mem=24G
#SBATCH --time=2-00:00:00
#SBATCH --output=/scratch/earasteh/Source_Localization/results/qc/run_full_pipeline_%j.out
#SBATCH --error=/scratch/earasteh/Source_Localization/results/qc/run_full_pipeline_%j.err

set -euo pipefail

PROJECT_ROOT="${PROJECT_ROOT:-/scratch/earasteh/Source_Localization}"
SCRIPT_DIR="${SCRIPT_DIR:-$PROJECT_ROOT/scripts}"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
session_filters=()
run_filters=()
save_npy=0
skip_verify=0
skip_recon=0
skip_convert=0
skip_transform=0
skip_extract=0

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
    --skip-verify)
      skip_verify=1
      shift
      ;;
    --skip-recon)
      skip_recon=1
      shift
      ;;
    --skip-convert)
      skip_convert=1
      shift
      ;;
    --skip-transform)
      skip_transform=1
      shift
      ;;
    --skip-extract)
      skip_extract=1
      shift
      ;;
    *)
      die "Unknown argument for run_full_dk_bold_pipeline.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_fir_runtime

# Keep FreeSurfer and related tools within the CPU allocation granted by Slurm.
export RECON_ALL_OPENMP="${RECON_ALL_OPENMP:-${SLURM_CPUS_PER_TASK:-1}}"
export OMP_NUM_THREADS="${OMP_NUM_THREADS:-${SLURM_CPUS_PER_TASK:-1}}"

shared_filters=()
subject_only_filters=()

for subject in "${subject_filters[@]}"; do
  shared_filters+=(--subject "$subject")
  subject_only_filters+=(--subject "$subject")
done
for session in "${session_filters[@]}"; do
  shared_filters+=(--session "$session")
done
for run_name in "${run_filters[@]}"; do
  shared_filters+=(--run "$run_name")
done

if [[ $skip_verify -eq 0 ]]; then
  "$SCRIPT_DIR/verify_tools_and_inputs.sh" "${shared_filters[@]}"
fi

if [[ $skip_recon -eq 0 ]]; then
  "$SCRIPT_DIR/run_freesurfer_recon_all.sh" "${subject_only_filters[@]}"
fi

if [[ $skip_convert -eq 0 ]]; then
  "$SCRIPT_DIR/convert_aparc_aseg_to_nifti.sh" "${subject_only_filters[@]}"
fi

if [[ $skip_transform -eq 0 ]]; then
  "$SCRIPT_DIR/transform_dk_to_func_space.sh" "${shared_filters[@]}"
fi

if [[ $skip_extract -eq 0 ]]; then
  extract_args=("${shared_filters[@]}")
  if [[ $save_npy -eq 1 ]]; then
    extract_args+=(--save-npy)
  fi
  "$SCRIPT_DIR/extract_all_dk_roi_bold.sh" "${extract_args[@]}"
fi

log "Full DK ROI BOLD pipeline finished successfully."
