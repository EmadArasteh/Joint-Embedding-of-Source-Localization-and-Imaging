#!/usr/bin/env bash
# Submit a single subject/session/run DK atlas transform and ROI extraction job on Slurm.

#SBATCH --job-name=dk_bold
#SBATCH --output=/scratch/earasteh/Source_Localization/results/qc/slurm-dk-bold-%j.out
#SBATCH --time=08:00:00
#SBATCH --cpus-per-task=2
#SBATCH --mem=16G

set -euo pipefail

PROJECT_ROOT="/scratch/earasteh/Source_Localization"
SCRIPT_DIR="$PROJECT_ROOT/scripts"

load_fir_modules() {
  # Fir batch jobs should load modules explicitly instead of relying on inherited shell state.
  if ! command -v module >/dev/null 2>&1; then
    [[ -f /etc/profile ]] && source /etc/profile
  fi
  if ! command -v module >/dev/null 2>&1 && [[ -f /etc/profile.d/modules.sh ]]; then
    source /etc/profile.d/modules.sh
  fi
  if ! command -v module >/dev/null 2>&1 && [[ -f /usr/share/Modules/init/bash ]]; then
    source /usr/share/Modules/init/bash
  fi

  command -v module >/dev/null 2>&1 || {
    echo "Could not initialize the environment modules command on this node." >&2
    exit 1
  }

  module load StdEnv/2023
  module load python/3.11
  module load scipy-stack/2024b
  module load nibabel/5.2.0
  module load freesurfer/8.0.0-1
  module load fsl
}

if [[ $# -ne 3 ]]; then
  echo "Usage: sbatch $0 <subject> <session> <run_name>" >&2
  exit 1
fi

subject="$1"
session="$2"
run_name="$3"

load_fir_modules

# Always read FreeSurfer outputs from the project results tree on Fir. The
# inherited cluster SUBJECTS_DIR can point to the read-only CVMFS install.
export SUBJECTS_DIR="$PROJECT_ROOT/results/freesurfer_subjects"

# This job assumes FreeSurfer has already completed for the subject.
"$SCRIPT_DIR/convert_aparc_aseg_to_nifti.sh" --subject "$subject"
"$SCRIPT_DIR/transform_dk_to_func_space.sh" --subject "$subject" --session "$session" --run "$run_name" --skip-qc
"$SCRIPT_DIR/qc_dk_alignment.sh" --subject "$subject" --session "$session" --run "$run_name"
"$SCRIPT_DIR/extract_all_dk_roi_bold.sh" --subject "$subject" --session "$session" --run "$run_name"
