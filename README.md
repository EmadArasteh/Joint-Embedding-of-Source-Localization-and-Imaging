# Source_Localization Pipeline: Methodology and Status

## What this project does

This project takes pre-existing fMRI data and produces region-wise BOLD time series.

In plain language, the workflow does the following:

1. It starts from each subject's anatomical MRI and functional MRI data.
2. It uses FreeSurfer to label brain regions on the anatomical scan.
3. It moves those region labels into the space of each fMRI run.
4. It reads the 4D BOLD fMRI data and extracts time series from the labeled regions.
5. It saves both:
   - ROI-average time series
   - voxel-by-voxel time series inside each ROI

Although the directory is called `Source_Localization`, the implemented workflow here is best understood as:

- anatomical parcellation with FreeSurfer
- atlas-to-fMRI alignment with FSL
- ROI and voxel-wise fMRI BOLD extraction

It does **not** perform raw DICOM conversion, fMRI preprocessing, or EEG dipole fitting inside this repository. Those steps are assumed to have already been completed before this pipeline starts.

## For someone new to the tools

### What is FreeSurfer?

FreeSurfer is a neuroimaging package that takes a structural brain MRI, usually a T1-weighted scan, and builds subject-specific anatomical segmentations and cortical parcellations.

The key FreeSurfer output used here is:

- `aparc+aseg.mgz`

That file is a 3D label image. Each voxel contains an integer label saying which anatomical region it belongs to, for example left hippocampus, right putamen, or a cortical parcel.

### What is FSL?

FSL is another neuroimaging package. In this project it is mainly used to transform the FreeSurfer label image from anatomical space into the space of each fMRI run.

The key FSL tool used here is:

- `flirt`

This is used with nearest-neighbor interpolation so that label numbers stay as label numbers and are not blurred into non-integer values.

### What is a NIfTI file?

NIfTI is the standard file format used here to store MRI and fMRI images.

Typical filename examples are:

- `something.nii`
- `something.nii.gz`

You can think of a NIfTI file as:

- a block of image numbers
- plus metadata that says how those numbers sit in space

The metadata includes things like:

- image dimensions
- voxel size
- orientation
- an affine transform telling software how voxel coordinates relate to real anatomical space

In this project, NIfTI files are the practical format used for most downstream processing.

Examples:

- a T1 anatomical scan in NIfTI is a 3D image
- a transformed atlas in NIfTI is also a 3D image
- a BOLD fMRI run in NIfTI is a 4D image because it contains many 3D volumes over time

### 3D NIfTI versus 4D NIfTI

This distinction is very important in this project.

#### 3D NIfTI

A 3D NIfTI has one value per voxel in space:

- dimensions like `X x Y x Z`

Examples in this repository:

- T1 anatomical image
- brain mask
- atlas label image such as `aparc+aseg_in_func.nii.gz`

#### 4D NIfTI

A 4D NIfTI has one value per voxel per time point:

- dimensions like `X x Y x Z x T`

where:

- `X, Y, Z` are spatial dimensions
- `T` is time

Examples in this repository:

- `func/..._bold...nii.gz`

So if a run has 240 time points, the 4D BOLD NIfTI is really a stack of 240 3D brain volumes.

### What numbers are actually inside these files?

The meaning depends on the file.

#### Anatomical T1 NIfTI

The numbers represent structural MRI intensity values.

They are used here mainly so FreeSurfer can identify anatomy and build subject-specific labels.

#### Atlas NIfTI

The numbers are not intensities in the usual sense. They are label IDs.

For example:

- one voxel might contain label `17`
- another voxel might contain label `1012`

Those integers mean region identities, not signal amplitudes.

That is why nearest-neighbor interpolation is used when moving atlas images between spaces.

#### 4D BOLD NIfTI

The numbers are BOLD signal values.

For one voxel, the value changes over time. That changing sequence is the voxel's BOLD time series.

So in simple terms:

- atlas NIfTI tells you "which region is this voxel?"
- BOLD NIfTI tells you "what is the signal value of this voxel at each time point?"

### What is a BOLD time series?

Each fMRI run is a 4D image:

- 3 spatial dimensions: `x, y, z`
- 1 time dimension: repeated image volumes over time

So each voxel has a sequence of BOLD values across time. This project extracts those values inside anatomical ROIs.

### What is an ROI?

ROI means Region Of Interest.

In this project there are two ROI modes:

1. A fixed requested ROI subset based on the EEG-driven Desikan-Killiany targets.
2. A full atlas mode that includes all atlas labels present in the transformed `aparc+aseg` image for a given run.

## How the pipeline gets from scans to BOLD time-series numbers

This is the central idea of the whole project.

The short version is:

1. start with anatomical and functional scans
2. create an atlas that labels brain regions on the anatomy
3. move that atlas into the exact voxel space of each fMRI run
4. use the atlas labels as a mask on the 4D BOLD image
5. read out the values over time

### Conceptual picture

Imagine one fMRI run as a 4D array:

- `bold[x, y, z, t]`

For any fixed voxel `(x, y, z)`, if you look across all `t`, you get that voxel's time series.

Now imagine the atlas as a 3D array:

- `atlas[x, y, z]`

Each voxel in `atlas` contains a label ID. If a voxel belongs to the left hippocampus, that voxel has the integer corresponding to left hippocampus.

Then the extraction problem becomes:

- find all `(x, y, z)` voxels where `atlas[x, y, z] == label_id`
- collect the BOLD values at those voxels across all time points

That gives a matrix like:

- `number_of_voxels_in_roi x number_of_time_points`

From that matrix, you can save:

- all voxel-wise time series
- the mean across voxels at each time point

### What is the practical path from scanner output to the final CSV files?

In the broad MRI workflow, the scanner originally produces raw acquisition data that is typically converted and preprocessed elsewhere.

This repository does **not** start from raw scanner files.

It starts from already prepared NIfTI inputs:

- anatomical NIfTI images
- preprocessed 4D BOLD NIfTI runs
- registration outputs telling how anatomical space relates to functional space

So the data flow inside this repository is:

1. T1 anatomical NIfTI is used by FreeSurfer.
2. FreeSurfer creates `aparc+aseg.mgz`, which is a subject-specific anatomical label map.
3. That label map is converted to NIfTI.
4. The atlas NIfTI is aligned to session anatomy and then to each run's BOLD space.
5. The final transformed atlas and the final 4D BOLD NIfTI are loaded together.
6. For each ROI label, the pipeline reads BOLD values from the voxels belonging to that label.
7. Those values are written out as CSV/NPY/JSON files.

### Why is alignment necessary before reading BOLD values?

Because the atlas and the fMRI run do not automatically live on the same voxel grid.

For example:

- the anatomical scan may have finer spatial resolution
- the fMRI run may have larger voxels
- the origin and orientation may differ

If you tried to read ROI values before alignment, you would be sampling the wrong brain locations.

So the atlas must first be transformed into the exact geometry of the BOLD image.

Only after that does it make sense to say:

- "these BOLD voxels belong to this ROI"

### What exactly happens when extracting one ROI?

For one ROI label:

1. the pipeline builds a mask from the atlas
2. it counts how many voxels belong to that ROI
3. it takes those voxel positions from the 4D BOLD image
4. it reads all time points from those voxels
5. it saves the voxel-wise matrix
6. it averages across voxels to get one ROI-mean time series

So for one ROI, there are two useful outputs:

- voxel-wise time series: one column per voxel, one row per time point
- ROI-mean time series: one value per time point after averaging across ROI voxels

### How this appears mathematically

Suppose:

- the transformed atlas says ROI `A` contains 120 voxels
- the BOLD run has 240 time points

Then for ROI `A`, the voxel-wise extraction gives a matrix of shape:

- `120 x 240`

or, when saved as CSV with rows as time:

- `240 rows x 120 voxel columns`

Then the ROI-mean time series is computed by averaging those 120 voxel values at each time point, producing:

- `240 values`

### How this is done in the actual extraction code

The Python extraction script:

- loads the atlas as a 3D array
- loads the BOLD image as a 4D array
- verifies that the atlas shape matches the BOLD spatial shape
- creates a mask for each label
- extracts `bold_data[mask, :]`
- averages across voxels with `np.nanmean(..., axis=0)` when the ROI mean is needed

So conceptually, the core operation is:

- spatial selection by atlas label
- time-series readout from the 4D BOLD image

### What is saved for voxel-wise outputs?

For each ROI, the voxel-wise output folder contains:

- `*_voxel_timeseries.csv`
- `*_voxel_metadata.csv`

The time-series CSV contains:

- one row per time point
- one column per voxel inside that ROI

The metadata CSV contains:

- the voxel column name
- its ROI label
- its voxel coordinates `x, y, z`

This is important because the time-series file alone gives signal values, but the metadata file tells you which spatial voxel each column corresponds to.

## Input data expected before running this pipeline

The pipeline assumes the directory below already exists:

- `/scratch/earasteh/Source_Localization/fMRI`

Inside that directory, the expected structure is:

```text
fMRI/
  sub-<subject>/
    ses-<session>/
      anat/
      func/
      reg/
```

The workflow observed subjects such as:

- `sub-pd001`
- `sub-pd002`
- `sub-pd003`
- ...

and sessions such as:

- `ses-1`
- `ses-2`

### Anatomical inputs

The pipeline looks for subject/session anatomical NIfTI files such as:

- `anat/<subject>_<session>_T1w.nii.gz`
- `anat/<subject>_<session>_T1w.nii`
- `anat/<subject>_<session>_T1w_brain.nii.gz`
- `anat/<subject>_<session>_T1w_brain.nii`

It also looks for a 2 mm anatomical reference when available:

- `anat/<subject>_<session>_T1w_brain_2mm.nii.gz`
- `anat/<subject>_<session>_T1w_brain_2mm.nii`
- `anat/<subject>_<session>_T1w_2mm.nii.gz`
- `anat/<subject>_<session>_T1w_2mm.nii`

These files are used for:

- running FreeSurfer
- defining the session anatomical reference space
- checking whether the fMRI run already matches the 2 mm anatomical space

### Functional inputs

The pipeline expects preprocessed functional BOLD runs under:

- `func/*_bold*_reg_2mm.nii.gz`
- `func/*_bold*_reg_2mm.nii`

These are the 4D BOLD datasets from which time series are extracted.

Each such file contains:

- many 3D brain volumes
- one volume per time point
- one signal value per voxel per time point

This is the file that ultimately provides the numbers written into the ROI and voxel-wise CSV outputs.

### Registration inputs

For each run, the pipeline expects registration support files under:

- `reg/<run_name>/example_func.nii.gz`
- `reg/<run_name>/highres2example_func.mat`
- optionally `reg/<run_name>/example_func2highres.mat`

These are assumed to have been created by an earlier preprocessing workflow outside this repository.

They are used to move the anatomical atlas into the correct functional space for each run.

### Fixed ROI config input

The requested EEG-driven ROI subset is stored in:

- `/scratch/earasteh/Source_Localization/config/dk_roi_targets.json`

This file contains the manually selected target ROI list and their FreeSurfer label names.

### External software and lookup tables

This project also depends on:

- FreeSurfer
- FSL
- Python with `nibabel`, `numpy`, and `pandas`
- `FreeSurferColorLUT.txt`

`FreeSurferColorLUT.txt` is the label lookup table that maps integer region IDs to human-readable region names.

## Important scope note

This repository assumes fMRI preprocessing has already been done elsewhere.

That means the following are **inputs**, not outputs of this project:

- preprocessed anatomical images
- preprocessed 4D BOLD images
- run-specific registration files under `reg/`

This project begins after those files already exist.

## What the pipeline generates

The main results tree is:

- `/scratch/earasteh/Source_Localization/results`

The important generated subdirectories are:

- `results/freesurfer_subjects/`
- `results/freesurfer_logs/`
- `results/dk_atlas_highres/`
- `results/dk_atlas_func_space/`
- `results/qc/`
- `results/bold_timeseries/`
- `results/bold_timeseries_all_rois/`

## Step-by-step methodology

### Step 1: Verify tools and input files

Script:

- `/scratch/earasteh/Source_Localization/scripts/verify_tools_and_inputs.sh`

This stage checks:

- that FreeSurfer and FSL tools are available
- that Python packages are installed
- that the ROI config exists
- that each requested subject/session/run has the needed input files

It writes reports such as:

- `results/qc/tool_check.txt`
- `results/qc/python_package_check.txt`
- `results/qc/verify_tools_and_inputs.tsv`

### Step 2: Choose a T1 image for each subject

Script:

- `/scratch/earasteh/Source_Localization/scripts/run_freesurfer_recon_all.sh`

For each subject, the pipeline chooses a T1-weighted image using this rule:

1. Prefer `ses-1`
2. If `ses-1` does not exist, fall back to `ses-2`

That choice is recorded in:

- `results/qc/freesurfer_t1_selection.tsv`

### Step 3: Run FreeSurfer `recon-all`

Script:

- `/scratch/earasteh/Source_Localization/scripts/run_freesurfer_recon_all.sh`

This is the most computationally heavy stage.

FreeSurfer reads the selected subject T1 image and creates a full subject-specific anatomical model. One important result is:

- `results/freesurfer_subjects/<subject>/mri/aparc+aseg.mgz`

This file is a subject-specific atlas with integer labels for cortical and subcortical regions.

Logs are written to:

- `results/freesurfer_logs/<subject>.log`

### Step 4: Convert `aparc+aseg.mgz` to NIfTI

Script:

- `/scratch/earasteh/Source_Localization/scripts/convert_aparc_aseg_to_nifti.sh`

FreeSurfer writes many files in `.mgz` format. This step converts the atlas into `.nii.gz` for easier use with the rest of the pipeline.

Conceptually, this is not changing the anatomical meaning of the atlas. It is changing the file format so the atlas can be handled more easily by the later FSL and Python steps.

Subject-level output:

- `results/dk_atlas_highres/<subject>/aparc+aseg.nii.gz`

### Step 5: Resample the atlas into session anatomical space

Script:

- `/scratch/earasteh/Source_Localization/scripts/transform_dk_to_func_space.sh`

Before going into functional space, the atlas is first resampled into the session anatomical image using:

- `mri_vol2vol --regheader`

Why this is done:

- FreeSurfer works in its own conformed anatomical space
- the anatomical image used by FSL registration may not be exactly the same voxel grid
- resampling into the session anatomical image reduces the risk of silent misalignment

Session-level output:

- `results/dk_atlas_highres/<subject>/<session>/aparc+aseg_in_highres.nii.gz`

### Step 6: Determine the correct target space for each fMRI run

Script:

- `/scratch/earasteh/Source_Localization/scripts/transform_dk_to_func_space.sh`

The script checks whether the 4D BOLD run matches:

1. the session 2 mm anatomical image
2. the run's `example_func.nii.gz`

It only applies a transform when the geometry match is safe.

This matters because the final extracted time series must come from the same voxel grid as the actual 4D BOLD file.

### Step 7: Transform the atlas into each run's functional space

Script:

- `/scratch/earasteh/Source_Localization/scripts/transform_dk_to_func_space.sh`

This step uses FSL `flirt` to move the atlas into run space.

Key details:

- input: atlas in session anatomical space
- reference: either the 2 mm anatomical image or `example_func.nii.gz`
- transform: `highres2example_func.mat` when needed
- interpolation: `nearestneighbour`

Nearest-neighbor interpolation is essential because this is a label image, not a continuous intensity image.

Run-level output:

- `results/dk_atlas_func_space/<subject>/<session>/<run>/aparc+aseg_in_func.nii.gz`

This run-specific atlas is one of the most important files in the project because it creates the direct bridge between:

- anatomical region labels
- the actual voxel grid of the 4D BOLD run

### Step 8: Quality control of atlas alignment

Script:

- `/scratch/earasteh/Source_Localization/scripts/qc_dk_alignment.sh`

This stage checks whether:

- the atlas in anatomical space matches the session anatomical image geometry
- the atlas in functional space matches the 4D BOLD geometry
- the transformed atlas still contains labels
- the atlas overlaps the non-zero field of view of the BOLD run

It writes QC tables and text reports under:

- `results/qc/`

and run-specific subdirectories such as:

- `results/qc/<subject>/<session>/<run>/`

### Step 9: Extract the fixed requested ROI subset

Scripts:

- `/scratch/earasteh/Source_Localization/scripts/extract_dk_roi_bold.py`
- `/scratch/earasteh/Source_Localization/scripts/extract_all_dk_roi_bold_with_voxels.sh`

This stage uses the fixed ROI list from:

- `config/dk_roi_targets.json`

For each ROI, it:

1. finds voxels in `aparc+aseg_in_func.nii.gz` with the matching label
2. reads the corresponding voxel values from the 4D BOLD image
3. computes the ROI-mean time series
4. saves the individual voxel time series as separate files

This is the exact step where the pipeline turns image data into tables of numbers.

Before this step, the data are mostly stored as MRI images.

After this step, the data become:

- CSV tables
- JSON metadata
- optional NumPy arrays

that can be used directly for downstream analysis.

Run-level outputs go to:

- `results/bold_timeseries/<subject>/<session>/<run>/`

### Step 10: Extract all atlas labels present in each run

Scripts:

- `/scratch/earasteh/Source_Localization/scripts/extract_all_aparc_aseg_bold_with_voxels.sh`
- `/scratch/earasteh/Source_Localization/scripts/extract_dk_roi_bold.py`

This stage is different from the fixed ROI extraction.

Instead of using only the requested ROI subset, it:

1. reads the transformed run-specific `aparc+aseg_in_func.nii.gz`
2. finds all non-zero labels present in that run
3. maps those labels to names using `FreeSurferColorLUT.txt`
4. generates a run-specific config file
5. extracts mean and voxel-wise BOLD time series for every available atlas label

Run-level outputs go to:

- `results/bold_timeseries_all_rois/<subject>/<session>/<run>/`

## Meaning of the main output files

### `results/freesurfer_subjects/<subject>/`

This is the full FreeSurfer subject directory. It contains many internal FreeSurfer files and is the source of `aparc+aseg.mgz`.

### `results/dk_atlas_highres/<subject>/aparc+aseg.nii.gz`

This is the converted FreeSurfer atlas in NIfTI format.

### `results/dk_atlas_highres/<subject>/<session>/aparc+aseg_in_highres.nii.gz`

This is the atlas resampled into the session anatomical image space.

### `results/dk_atlas_func_space/<subject>/<session>/<run>/aparc+aseg_in_func.nii.gz`

This is the atlas transformed into the exact voxel grid used for BOLD extraction for that run.

### `roi_mean_timeseries.csv`

This file contains ROI-average BOLD values across time.

Interpretation:

- rows = time frames
- columns = ROIs

### `roi_mean_timeseries.npy`

Optional NumPy version of the ROI-mean matrix.

### `roi_voxel_summary.csv`

This gives a compact summary for each ROI:

- ROI name
- label ID
- number of voxels in that ROI for that run

### `roi_metadata.json`

This stores run metadata such as:

- subject
- session
- run name
- atlas path
- BOLD path
- config path
- ROI ordering

### `roi_voxel_file_manifest.csv`

This is the lookup table for voxel-wise outputs.

For each ROI it records:

- ROI name
- label ID
- voxel count
- path to the ROI voxel time-series file
- path to the matching ROI voxel metadata file

### `roi_voxel_timeseries/<ROI>_voxel_timeseries.csv`

This is the voxel-wise BOLD time series for one ROI.

Interpretation:

- rows = time frames
- columns = voxels inside that ROI

### `roi_voxel_timeseries/<ROI>_voxel_metadata.csv`

This tells you what each voxel column means.

It maps each voxel column to:

- ROI name
- label ID
- voxel column name
- voxel coordinates `x, y, z`
- flattened voxel index

### `all_runs_roi_summary.csv`

This is an aggregate summary file created by concatenating per-run `roi_voxel_summary.csv` files.

There is one aggregate summary under:

- `results/bold_timeseries/all_runs_roi_summary.csv`
- `results/bold_timeseries_all_rois/all_runs_roi_summary.csv`

## Difference between the two BOLD output trees

### `results/bold_timeseries/`

This contains outputs for the fixed, requested ROI subset defined in:

- `config/dk_roi_targets.json`

These are the ROIs originally requested from the EEG-related target list.

### `results/bold_timeseries_all_rois/`

This contains outputs for all atlas labels present in each transformed run-specific atlas.

This includes many more structures than the fixed ROI subset, such as:

- cortical parcels
- white matter labels
- ventricles
- cerebellar labels
- subcortical structures

## What is the master script now?

The recommended one-command regeneration script is:

- `/scratch/earasteh/Source_Localization/run_generate_all_results.sh`

This script is a Slurm batch script and requests a CPU node with:

- `8` CPUs
- `64G` RAM
- `7` days wall time

It runs, in order:

1. input and software verification
2. FreeSurfer `recon-all`
3. atlas conversion to NIfTI
4. atlas transformation into run-specific functional space
5. QC
6. fixed requested ROI extraction with voxel-wise outputs
7. full atlas ROI extraction with voxel-wise outputs

## Restartability

The pipeline is designed to be restartable.

This means that rerunning the scripts should usually:

- skip already completed FreeSurfer subjects
- skip already converted atlases
- skip already current transformed atlases
- skip already current ROI extraction outputs

This is important because FreeSurfer and full voxel-wise extraction can be expensive.

## Current status

The pipeline is no longer just a scaffold. The `results/` directory now contains generated outputs, including:

- FreeSurfer subject folders
- FreeSurfer logs
- high-resolution atlas files
- run-specific transformed functional-space atlas files
- QC reports
- fixed requested ROI BOLD outputs
- full atlas ROI BOLD outputs

The new top-level regeneration script exists at:

- `/scratch/earasteh/Source_Localization/run_generate_all_results.sh`

The full-ROI extraction script exists at:

- `/scratch/earasteh/Source_Localization/scripts/extract_all_aparc_aseg_bold_with_voxels.sh`

The fixed requested ROI voxel-wise extraction script exists at:

- `/scratch/earasteh/Source_Localization/scripts/extract_all_dk_roi_bold_with_voxels.sh`

## Practical interpretation

If someone who does not know FreeSurfer or FSL asks, "What is this repository doing?", the shortest accurate answer is:

This repository takes already preprocessed anatomical and fMRI data, uses FreeSurfer to define subject-specific anatomical brain regions, aligns those regions into each fMRI run with FSL, and then extracts both ROI-average and voxel-wise BOLD time series for either a requested ROI subset or all atlas regions.

## Recommended command to regenerate everything

```bash
sbatch /scratch/earasteh/Source_Localization/run_generate_all_results.sh
```

To restrict the run to a subject, session, or run:

```bash
sbatch /scratch/earasteh/Source_Localization/run_generate_all_results.sh \
  --subject sub-pd023 \
  --session ses-1 \
  --run sub-pd023_ses-1_run-1_task-mv_bold_corrected_smoothed_reg_2mm
```
