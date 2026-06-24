# DK Surface Visualization

This folder now has one recommended visualization entrypoint:

- `/scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh`

It wraps the core renderer:

- `/scratch/earasteh/Source_Localization/vizualize/render_dk_roi_surface_views.py`

## What the bash runner does

The bash runner can:

- render one specific `roi_voxel_summary.csv`
- discover every `roi_voxel_summary.csv` under `results/bold_timeseries/`
- generate all requested presentation figures for each run
- write a TSV manifest with the final contact sheet, GIF, legend, and metadata paths

By default it renders all three visualization modes:

- `selected`
- `full_dk`
- `selected_on_full_dk`

## Recommended usage

Render all three figures for one run:

```bash
bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
  --roi-summary /scratch/earasteh/Source_Localization/results/bold_timeseries/sub-pd001/ses-1/sub-pd001_ses-1_run-1_task-mv_bold_corrected_smoothed_reg_2mm/roi_voxel_summary.csv
```

Render all matching runs for a subject/session:

```bash
bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
  --subject 'sub-pd001' \
  --session 'ses-1'
```

Render only the full-atlas and overlay figures:

```bash
bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
  --subject 'sub-pd00*' \
  --modes full_dk,selected_on_full_dk
```

Preview commands without running them:

```bash
bash /scratch/earasteh/Source_Localization/vizualize/run_dk_surface_visualizations.sh \
  --subject 'sub-pd001' \
  --dry-run
```

## Outputs

For each run and mode, outputs are written under:

- `<output_root>/<run_name>_surface_viz_selected/`
- `<output_root>/<run_name>_surface_viz_full_dk/`
- `<output_root>/<run_name>_surface_viz_selected_on_full_dk/`

Each mode-specific directory contains:

- hemisphere screenshots for lateral, medial, superior, and inferior views
- `contact_sheet.png`
- `gif/bihemisphere_rotation.gif`
- `roi_color_legend.csv`
- `roi_legend.png`
- `roi_names_sorted.txt`
- `metadata.json`
- logs, generated labels, and TCL scripts

The bash runner also writes:

- `dk_surface_visualization_manifest.tsv`

That manifest records the run, mode, ROI summary path, output directory, contact sheet path, GIF path, legend path, and metadata path.

## Core renderer notes

`render_dk_roi_surface_views.py` remains the core implementation and still supports direct one-off use if needed for debugging or development.

The renderer expects:

- `xvfb-run`
- `mri_annotation2label`
- `tksurfer`
- Python with Pillow (`PIL`)

The bash wrapper is now the normal way to generate the full presentation-ready figure set.
