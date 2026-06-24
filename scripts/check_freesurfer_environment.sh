#!/usr/bin/env bash
# Check the FreeSurfer/FSL/Python runtime expected by the DK ROI pipeline on Fir.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

ensure_base_directories
initialize_fir_runtime

license_path="${FS_LICENSE:-${HOME}/.licenses/freesurfer.lic}"

[[ -n "${FREESURFER_HOME:-}" ]] || die "FREESURFER_HOME is not set after runtime initialization"
[[ -f "$license_path" ]] || die "FreeSurfer license file is missing: $license_path"
command -v recon-all >/dev/null 2>&1 || die "recon-all is not available on PATH"
command -v mri_convert >/dev/null 2>&1 || die "mri_convert is not available on PATH"
command -v mri_vol2vol >/dev/null 2>&1 || die "mri_vol2vol is not available on PATH"
command -v flirt >/dev/null 2>&1 || die "flirt is not available on PATH"
command -v fslmaths >/dev/null 2>&1 || die "fslmaths is not available on PATH"
command -v fslmeants >/dev/null 2>&1 || die "fslmeants is not available on PATH"
python3 -c 'import nibabel, numpy, pandas' >/dev/null 2>&1 || die "python3 cannot import nibabel, numpy, and pandas"

printf 'FREESURFER_HOME=%s\n' "$FREESURFER_HOME"
printf 'FS_LICENSE=%s\n' "$license_path"
printf 'FSLDIR=%s\n' "${FSLDIR:-UNSET}"
printf 'SUBJECTS_DIR=%s\n' "$SUBJECTS_DIR"
printf 'recon-all=%s\n' "$(command -v recon-all)"
printf 'mri_convert=%s\n' "$(command -v mri_convert)"
printf 'mri_vol2vol=%s\n' "$(command -v mri_vol2vol)"
printf 'flirt=%s\n' "$(command -v flirt)"
printf 'fslmaths=%s\n' "$(command -v fslmaths)"
printf 'fslmeants=%s\n' "$(command -v fslmeants)"

mri_convert --version | sed -n '1,2p'
python3 -c 'import nibabel, numpy, pandas; print("python_packages=ok")'

log "FreeSurfer/FSL/Python environment check passed."
