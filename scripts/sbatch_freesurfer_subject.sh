#!/usr/bin/env bash
# Submit a single-subject FreeSurfer job on a Slurm cluster.

#SBATCH --job-name=fs_recon
#SBATCH --output=/scratch/earasteh/Source_Localization/results/freesurfer_logs/slurm-fs-recon-%j.out
#SBATCH --time=48:00:00
#SBATCH --cpus-per-task=8
#SBATCH --mem=32G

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
  module load freesurfer/8.0.0-1
  module load fsl
}

if [[ $# -ne 1 ]]; then
  echo "Usage: sbatch $0 <subject>" >&2
  exit 1
fi

subject="$1"

load_fir_modules

# Always write subjects into the project results tree on Fir. The cluster
# environment may export SUBJECTS_DIR inside the read-only FreeSurfer install.
export SUBJECTS_DIR="$PROJECT_ROOT/results/freesurfer_subjects"
export RECON_ALL_OPENMP="${RECON_ALL_OPENMP:-${SLURM_CPUS_PER_TASK:-1}}"

"$SCRIPT_DIR/run_freesurfer_recon_all.sh" --subject "$subject"
