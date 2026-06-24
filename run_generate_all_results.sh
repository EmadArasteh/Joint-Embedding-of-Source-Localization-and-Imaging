#!/usr/bin/env bash
# Regenerate the full Source_Localization results tree with one restartable Slurm job.
#
# Submit with:
#   sbatch /scratch/earasteh/Source_Localization/run_generate_all_results.sh
#
# This wrapper covers:
# - tool/input verification
# - FreeSurfer recon-all
# - aparc+aseg conversion to NIfTI
# - atlas transform into functional space + QC
# - targeted ROI mean + voxel-wise BOLD extraction
# - full aparc+aseg ROI mean + voxel-wise BOLD extraction
#
# It is safe to rerun because the stage scripts are restartable and skip current outputs.

#SBATCH --job-name=src_loc_all_results
#SBATCH --account=def-mmckeown_cpu
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=8
#SBATCH --mem=64G
#SBATCH --time=7-00:00:00
#SBATCH --output=/scratch/earasteh/Source_Localization/results/qc/run_generate_all_results_%j.out
#SBATCH --error=/scratch/earasteh/Source_Localization/results/qc/run_generate_all_results_%j.err

set -euo pipefail

PROJECT_ROOT="${PROJECT_ROOT:-/scratch/earasteh/Source_Localization}"
SCRIPT_DIR="${SCRIPT_DIR:-$PROJECT_ROOT/scripts}"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
session_filters=()
run_filters=()
skip_verify=0
skip_recon=0
skip_convert=0
skip_transform=0
skip_targeted_rois=0
skip_all_rois=0
save_full_roi_npy=0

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
    --skip-targeted-rois)
      skip_targeted_rois=1
      shift
      ;;
    --skip-all-rois)
      skip_all_rois=1
      shift
      ;;
    --save-full-roi-npy)
      save_full_roi_npy=1
      shift
      ;;
    *)
      die "Unknown argument for run_generate_all_results.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_fir_runtime

cpu_threads="${SLURM_CPUS_PER_TASK:-8}"
export RECON_ALL_OPENMP="${RECON_ALL_OPENMP:-$cpu_threads}"
export OMP_NUM_THREADS="${OMP_NUM_THREADS:-$cpu_threads}"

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

if [[ $skip_targeted_rois -eq 0 ]]; then
  targeted_args=("${shared_filters[@]}" --save-npy)
  "$SCRIPT_DIR/extract_all_dk_roi_bold_with_voxels.sh" "${targeted_args[@]}"
fi

if [[ $skip_all_rois -eq 0 ]]; then
  full_roi_args=("${shared_filters[@]}")
  if [[ $save_full_roi_npy -eq 1 ]]; then
    full_roi_args+=(--save-npy)
  fi
  "$SCRIPT_DIR/extract_all_aparc_aseg_bold_with_voxels.sh" "${full_roi_args[@]}"
fi

log "Full Source_Localization results pipeline finished successfully."
