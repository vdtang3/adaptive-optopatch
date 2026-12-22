# Adaptive Optopatch

MATLAB package for planning and running Optopatch experiments alongside
Luminos. A persistent FOV stores canonical cell ROIs, stable IDs, recording and
stimulation eligibility, and per-cell Blue-light calibrations. Available
stimulation backends depend on the Luminos rig:

- `1p_dmd`: logical soma masks transformed by Luminos through `DMD_Blue`.
- `2p_spiral`: soma centers and radii passed to the Luminos scanning device.

### Spinning Upright 1P support

The Luminos `Spinning_Upright` rig selects a separate 1P profile. Its voltage
camera is **Orca Flash Orange** (serial `002312`); **Orca Flash Blue** (serial
`001339`) is not used for the voltage reference. AO commands blue stimulation
through `mod488` on `Dev1/ao0`, `shutter488` on `Dev1/port0/line0`, and the
Blue DMD trigger on `Dev1/port0/line4`. The active Luminos protocol retains
control of recording illumination (`mod607` and `shutter607`). AO does not
control `PatchCmd` or the 780 nm LED. There is no declared OBIS device on this
rig, so the run archives OBIS power as unavailable and rejects an OBIS power
override. The 2P spiral backend is unavailable on Spinning Upright.

AO also records `Dev1/ai12` as `AO_AI12_monitor_unverified` during each
Spinning Upright acquisition. If the active waveform already contains that
input, AO retains its existing name and adds no duplicate. The raw voltage
samples are archived with Luminos's DAQ data. Confirm the physical connection
and an optical response before interpreting this channel as a photodiode or
using it to time delivered blue light.

Install this package on the MATLAB path alongside the Luminos version that
contains the `Spinning_Upright` user tab configuration. Before the first live
run, select the Orange camera snapshot, verify both DMD calibrations were made
against that camera, inspect the active Luminos waveform, and check blue light
at the sample with a low `mod488` command. The DMD transform and physical light
output still require validation on the rig; the software checks calibration
identity and refuses missing or identity transforms.

### Spinning Upright: dark start and clock

Every Spinning Upright acquisition starts dark. The first 2.000 physical
seconds run the camera and DAQ with 607 nm held at exactly 0 V on mod607 while
the disk settles; then the protocol runs unchanged, with its own lit
pre-stimulus baseline, pulses and post-stimulus time. No lit time is added.
(Until 2026-12-22 these two seconds were lit; records from before then say
`startup_baseline_illuminated` is absent or true.)

- **AO owns mod607 and shutter607** for the acquisition, as it owns mod594 on
  the VU. Set the plan's Orange recording voltage; there is no default. mod607
  goes to 0 V before shutter607 opens and before arming, plays 0 V for the
  dark start, the recording voltage after, and 0 V on its last sample. After a
  run, an abort or an error it is left at 0 V and shutter607 closed; the
  live-view level is not restored. Remove any mod607 record from the
  Waveforms protocol: a non-constant one is refused, a constant one is
  replaced.
- **The clock.** The DAQ outputs are clocked by the Orca Flash Orange line
  sync on PFI0, so one sample is one camera line, not 1/rate seconds. The dark
  start is `ceil(2.000 s x f_max)` samples, where `f_max` is a verified upper
  bound on that clock recorded on the rig in `config/rig_settings.local.json`
  (`sample_clock_maximum_rate_hz` with `sample_clock_evidence`; template in
  `config/rig_settings.example.json`). Without it the plan is not ready.
  `adaptive_optopatch.measure_line_clock_rate(experimentDirectory)` estimates
  the rate from a free-running archive (102.6 kHz from 2026-11-20 173632) as
  evidence for a person to judge, not a value the code adopts. On the DAQ's
  internal timebase no bound is needed.
- **One schedule.** `Update plan` applies the dark start to every acquisition
  (`apply_startup_dark_schedule`); the waveform preview, preflight, frozen
  manifest, runner, frame map and archived record all read it, and the runner
  refuses a plan whose timing no longer matches the rig. A protocol whose
  first pulse is at its time zero is refused: it would have no lit imaging
  before stimulation.
- **Timing checks.** Preflight and the runner refuse a missing DAQ rate, an
  unknown clock, a DAQ-triggered camera whose trigger counter output (Ctr0 ->
  PFI12) is also the start trigger, and a DAQ-triggered ROI taller than the
  verified row limit (provisionally 160 rows; set
  `verified_maximum_camera_rows` after measuring). Free-running is not
  limited.
- **Requested, predicted, measured.** Each archived pulse carries its
  protocol time (`requested_onset_s`), its output sample (`onset_sample`), a
  lower bound on its physical time, and the record carries `camera_vsync`:
  the VSYNC-measured frame spacing, with skipped DAQ triggers or free-running
  gaps reported and warned about.
- `inspect_acquisition()` measures the 12-frame disk pattern on lit frames only.
  It leaves the raw movie unchanged.

## Audit task orchestration

The repository includes a conservative local harness for running bounded audit
fixes in isolated Git worktrees. It automates process bookkeeping; review and
scientific decisions remain human responsibilities.

```bash
./ao-agent status
./ao-agent run                    # collect finished workers and fill free slots
./ao-agent launch C2              # launch one eligible task
./ao-agent launch C2 --dry-run    # show worktree and Claude command only
./ao-agent approve C2             # cherry-pick, retest main, push, and clean up
./ao-agent reject C2
./ao-agent cleanup C2
```

Durable queue definitions are in `agent_tasks/tasks.json`; shared worker rules
and short task handoffs are separate Markdown files. The JSON records IDs,
dependencies, the `main` base policy, model, tests, and expected touch areas.
C3 is blocked until C2 is reviewed and integrated because both affect staged
2P release logic.

Runtime state, generated prompts, and logs are written atomically beneath the
ignored `.ao-agent/` directory. Worktrees are created outside the repository at
`../.ao-agent-worktrees/adaptive-optopatch/<task-id>`, each from the current
local `main` SHA on an `agent/<id>-<title>` branch. At most three workers are
live by default. Completed workers must leave exactly one commit and a clean
worktree. The harness serializes focused and full MATLAB test runs, then pushes
the tested review branch and waits for explicit approval.

Approval verifies the recorded base, tested commit, and remote branch; prints
the diff summary; and refuses to proceed unless the authoritative checkout is
clean and local `main` equals `origin/main`. It cherry-picks only the approved
commit, runs the full suite on `main`, and pushes without force. A cherry-pick
conflict is left untouched, recorded as `integration_conflict`, and reported
for manual semantic resolution. Failed integration tests leave the unpushed
commit on local `main` for inspection.

Successful integration removes the clean worktree plus local and remote review
branches, then unlocks dependencies. Manual cleanup also refuses active,
conflicted, or dirty worktrees so untracked user files are preserved. Human
work still includes reviewing the pushed diff, deciding whether to approve,
resolving semantic conflicts, and deciding what to do after an integration
test or push failure. The harness never launches audit work during its own
tests.

`AdaptiveOptopatchApp` is the primary operator interface. Reference annotation,
protocol configuration, target/waveform preview, preflight, immutable run-plan
archiving, acquisition, checkpointing, and resume are one continuous workflow.
The established standalone guarded 1P and 2P interfaces remain available for
commissioning workflows.

Session state itself belongs to `adaptive_optopatch.AdaptiveOptopatchController`,
which can be created without a figure. It owns the reference FOV, canonical soma
polygons and stable cell IDs, per-cell decisions, editable plan parameters, the
loaded protocol, the frozen run, and the run lifecycle, and it rejects mutations
that would corrupt a live acquisition. The GUI is a client: `app.Controller` is
that object, widgets render `controller.getState()`, and callbacks call
controller actions. See [Headless controller API](#headless-controller-api).

## Primary workflow

Start the unified app in the same MATLAB process as Luminos:

```matlab
app = launch_adaptive_optopatch_gui(luminosApp);
```

Then use one window:

```text
Load Camera 1 snapshot
→ annotate soma ROIs
→ save/reload the persistent FOV
→ tune Orange and Blue masks
→ choose 1P DMD or 2P spiral
→ load pulse_protocol.mat
→ configure mod488/Pockels voltage and hardware limits
→ preview targets and waveforms
→ optionally check configuration
→ run next or run all
```

Pulse protocol definitions describe experimental structure and explicit
parameter overrides without naming ROI IDs. At plan-build time Adaptive
Optopatch selects the current Stim-enabled cells, resolves protocol/FOV/GUI
values, and freezes literal acquisition schedules. The acquisition GUI loads
protocol data; it never executes a protocol-generation script.

### 1. Generate a pulse protocol

The three core 1P experiments share a 10 ms Blue pulse, so the per-cell voltage
stored by the calibration ramp is the calibration for the pulse actually used in
the screens.

| Script | Experiment | Pulse | Per cell |
|---|---|---|---|
| `create_single_cell_ramp_protocol.m` | Blue power calibration | 10 ms | ascending voltage blocks |
| `create_connectivity_round_robin_protocol.m` | Connectivity screen | 10 ms | 1000 single pulses in 10 explicit chunks (1500 in 15 optional) |
| `create_stp_screen_protocol.m` | Short-term plasticity screen | 10 ms | 300 trains of 5 pulses at 20 Hz |

Connectivity and STP are explicit FOV-specific `multi_target_continuous`
acquisitions: edit `target_cell_ids` at the top of the script, run it, and the
realized cross-target schedule is frozen into the artifact. Both leave
`command_voltage_v = NaN` so resolution reaches each cell's calibrated
`selected_blue_voltage_v`.

```matlab
% pulse-protocols/create_connectivity_round_robin_protocol.m
target_cell_ids = compose("cell_%03d", (1:10)');
total_pulses_per_cell = 1000;               % 1500 for the higher-SNR version
pulses_per_cell_per_chunk = 100;            % one FLUT playlist per chunk
pulse_duration_s = 0.010;
preferred_global_spacing_s = 0.020;         % global onset-to-onset cadence
minimum_same_cell_post_pulse_gap_s = 0.100; % dark time after a cell's pulse ends
base_random_seed = 3001;                    % chunk k uses seed + k - 1
```

Each chunk is an explicit independently randomized acquisition. Keep normal AO
Repeats at 1: Repeat deliberately replays an already-realized schedule. The
generator rejects a chunk whose event-count playlist exceeds the executable
4096-entry FLUT capacity and advises reducing `pulses_per_cell_per_chunk`.

```matlab
% pulse-protocols/create_stp_screen_protocol.m
target_cell_ids = compose("cell_%03d", (1:10)');
trains_per_cell = 300;                        % n at each of P1..P5
pulses_per_train = 5;
frequency_hz = 20;
pulse_duration_s = 0.010;
preferred_inter_train_gap_s = 0.020;          % train end to a DIFFERENT cell's P1
minimum_same_cell_post_train_gap_s = 1.000;   % recovery after this cell's own P5
```

Both schedulers stimulate other cells while a target is inside its recovery
window and insert idle time only when no target is eligible. STP interleaves
targets at TRAIN granularity only; it never emits ROI1-P1, ROI2-P1, ROI1-P2,
which would build a repeated millisecond-scale spike pairing between
stimulated neurons.

### 4 pulses + ramp

An ordinary, non-dithered protocol: four 500 ms pulses with 500 ms gaps, then a
1 s linear ramp.

```matlab
% pulse-protocols/create_four_pulse_ramp_protocol.m
pulse_voltage_v = NaN;        % REQUIRED: the four squares, (0,5] V
ramp_end_voltage_v = NaN;     % REQUIRED: where the ramp finishes, (0,5] V
```

**All Stim-enabled cells at once.** The Blue pattern is the pixelwise union
of every enabled cell's adjusted mask, written once and held for the whole
acquisition, and the pulse/ramp train runs once over all of them. Nothing
sequences through cells. Both amplitudes are therefore global and both are
required: one waveform drives a union of cells with different Blue
calibrations, so there is no per-cell voltage for an unset one to defer to.

Relative to the start of stimulation:

| Window | What |
| --- | --- |
| 0.000–0.500 s | pulse 1 at `pulse_voltage_v` |
| 0.500–1.000 s | dark |
| 1.000–1.500 s | pulse 2 |
| 1.500–2.000 s | dark |
| 2.000–2.500 s | pulse 3 |
| 2.500–3.000 s | dark |
| 3.000–3.500 s | pulse 4 |
| 3.500–4.000 s | dark |
| 4.000–5.000 s | ramp, 0 V rising linearly to `ramp_end_voltage_v` |

The 5 s above is the STIMULUS. The ACQUISITION also carries AO's usual
`pre_delay_s` and `post_delay_s` (100 ms each by default), so it is 5.2 s —
5200 camera frames at the 1 ms cadence AO imposes.

**No blanket dithering.** The protocol carries no `blanket_depolarization`
block, so there is no 20/80 cycle, no blanket mask, no millisecond DMD
alternation and no target-onset guard. The Blue DMD holds that one static
union mask for the whole acquisition, its advance line sits at its declared
neutral throughout, and mod488 alone shapes the intensity.
`TestFourPulseRampProtocol` asserts all of that, including that the blanket
planner refuses to build a state table for it.

The ramp is a continuous rise on mod488, which is a different thing from the
whole-FOV and single-cell "ramps": those are series of short rectangular
pulses at stepped voltages with dark gaps, i.e. ramps in the sense of a
voltage SERIES. The event table says which it is with a `command_waveform`
column (`rectangular` or `linear_ramp`); a protocol without that column is
entirely rectangular, which is every protocol written before this one.

Generators for Blue-mask titration, DMD diagnostics, mixed 1P/2P commissioning,
and custom schedules are also in `pulse-protocols/`. Protocol schema 4 separates
ROI-independent experiment definitions from fully resolved acquisitions. Target
policy, acquisition boundaries, and event order are explicit. Resolution follows
event, then acquisition/protocol, then per-cell FOV, then GUI precedence;
unresolved required values fail before freezing.

For the EPSP workflow, use `create_single_cell_ramp_protocol.m` to apply an
ordered voltage ramp separately to every Stim-enabled cell, store the chosen
per-cell voltages in the FOV, then generate and load the connectivity or STP
screen. Those screens resolve the current cells and voltages only when the run
is built and frozen.

### 2. Open Adaptive Optopatch

ROI, eligibility, mask, protocol, mode, and voltage edits remain directly
editable; they do not create a validation gate. Preview always rebuilds from
the current controls. Every new run action rebuilds current state, performs
mandatory hardware and compatibility preflight, and then creates an
`adaptive_optopatch_run_*` directory containing `reference_model.mat`,
`pattern_bundle.mat`, `fov_state.mat`, `pulse_protocol.mat`,
`trial_manifest.mat`, and `planning_session.mat` before acquisition starts.
Execution and resume use those frozen values, not later editable controls.
Planning controls are disabled while the backend is running. `Resume run…`
loads an existing frozen run and its checkpoint. The diagnostic configuration
check runs the same preflight but is not a prerequisite for running.

Once a run is frozen, `Run next` and `Run all` continue it: editable edits made
between acquisitions - a per-cell calibration decision, say - never silently
replace it. `Freeze new run` is the explicit way to finish with the active run
and start another from the current editable state. It makes the new run active
and reports the run it replaced; that run's frozen artifacts stay on disk and
can still be continued with `Resume run…`.

`Preview` shows the resolved experiment, not the planning defaults: Blue masks
are drawn at each resolved per-event adjustment, Orange at the resolved
expansion, and 2P spirals at the resolved radius, density, and pulse duration,
using the targeting transform the run will be executed with. The status line
says whether it is showing resolved or bundle-default values.

For local development, create the no-hardware Luminos-compatible backend and
pass it to the same GUI launcher used during experiments:

```matlab
luminosApp = simulatedLuminosApp();
app = launch_adaptive_optopatch_gui(luminosApp);
```

The title contains `[SIMULATION]`, and acquisitions are dispatched only to
`SimulatedLuminosApp`. Loading a Snap or saved FOV automatically makes the
simulated Camera 1 ROI and binning represent that reference. Simulation never
sends hardware output.

There are no modality-specific production runner GUIs. The unified app owns
both 1P and 2P planning, freezing, execution, checkpointing, and resume.

### Quick-look completed acquisitions

For a rapid experiment sanity check, select a completed Luminos experiment or
pass its exact directory:

```matlab
inspect_acquisition
inspect_acquisition("path/to/luminos/experiment")
```

The viewer follows the acquisition record's explicit run/reference link and
fails if that link is missing, broken, or conflicting. It extracts traces from
the frozen reference's canonical biological soma masks with background,
motion, and photobleach correction disabled. The bottom panel plots the saved
executed `adaptive_optopatch_record.pulse_schedule`: mod488 for 1P or Pockels
for 2P. For staged 2P this deliberately uses the executed schedule rather than
the separate untouched frozen schedule.

To analyze many completed acquisitions unattended, so that later
`inspect_acquisition` calls open instantly from each folder's
`inspection_analysis.mat`, pass their exact directories:

```matlab
summary = batch_inspect_acquisitions(["path/to/experiment_1"; "path/to/experiment_2"]);
```

Sessions with a valid cache are reported as `cached` and skipped (`Force=true`
re-analyzes them); a failing session is reported as `failed` and the batch
continues (`ContinueOnError=false` stops instead). No figures are built unless
`GenerateFigures=true`. For a single acquisition,
`inspect_acquisition(path, "GenerateFigure", false)` does the same analysis-only
pass; `"Visible","off"` by contrast still builds and exports the figure.

New acquisition records store the reference link as a platform-independent
`Snaps/<run-folder>/reference_model.mat` path relative to the recording/date
folder. The viewer also repairs legacy absolute Windows or Linux links by
recovering their `Snaps/...` suffix and attaching it to the current recording
root; opening an acquisition never rewrites its saved metadata.

## First installation on the VU

### Requirements

- Windows VU computer with MATLAB R2023b.
- MATLAB Image Processing Toolbox.
- Luminos with the synchronized combined Dev1/Dev2 implementation.
- Dev1 and Dev2 clock/trigger cabling installed and tested.
- This complete `adaptive_optopatch` folder, including the
  `+adaptive_optopatch` and `tests` subfolders.

Clone or copy the repository to a location visible to the VU, for example:

```text
Z:\Lab\code\adaptive_optopatch
```

In the same MATLAB process that will run Luminos:

```matlab
packageRoot = "Z:\Lab\code\adaptive_optopatch";
addpath(packageRoot)

which launch_adaptive_optopatch_gui
which launch_galvo_calibration_gui
which verify_vu_setup
```

Each `which` command should resolve to the copied repository. Do not add a
different or older Adaptive Optopatch checkout earlier on the MATLAB path.

Choose a persistent calibration/configuration location:

```matlab
setenv("ADAPTIVE_OPTOPATCH_CONFIG_ROOT", ...
    "Z:\Lab\Virtual_Upright\AdaptiveOptopatchConfig")

adaptive_optopatch.galvo_calibration_store_root()
```

The displayed path should end in `Virtual_Upright`. Put the `addpath` and
`setenv` commands in the VU MATLAB `startup.m` after the first successful test,
or configure the environment variable permanently in Windows.

### Enabling the Adaptive Optopatch tab in the Luminos interface

Nothing further is required. The `addpath(packageRoot)` above is exactly what
Luminos looks for: `Rig_Control_App.getAdaptiveOptopatchController` checks
whether `adaptive_optopatch.AdaptiveOptopatchController` resolves on the MATLAB
path and, if it does, builds one controller for the session. Luminos commits no
path of its own, and a rig without this repository reports Adaptive Optopatch as
unavailable and is otherwise unaffected.

The path is read at first use rather than at Luminos startup, so adding it to an
already-running session and reopening the tab is enough.

There is exactly one controller per Luminos session, and every frontend is a
view of it. Open the MATLAB planning GUI the usual way and it attaches to that
same controller rather than building a second one:

```matlab
gui = launch_adaptive_optopatch_gui(app);   % app is the Rig_Control_App
```

The interface's Adaptive Optopatch tab then shows the same session the GUI is
editing, and can drive it. One write endpoint and six reads:

| Endpoint | Direction | What it does |
| --- | --- | --- |
| `get_adaptive_optopatch_state_js` | read | `controller.getState()`. Polled about once a second. Carries no image, mask, waveform or manifest. |
| `get_adaptive_optopatch_reference_image_js` | read | The reference FOV as a flat uint8 column-major list. Fetched only when `fov.reference_revision` changes, and the caller **names** the `fov.reference_revision` it believes is loaded: pixels come back only if that is still the one, so a frontend never attributes unverified pixels to a field of view. |
| `get_adaptive_optopatch_reference_choices_js` | read | `controller.referenceChoices()` — camera snapshots and saved FOVs in one typed listing. Read on demand, never on the poll. |
| `get_adaptive_optopatch_snapshot_choices_js` | read | `controller.snapshotChoices()` — the snapshot-only listing, still available. Read on demand. |
| `get_adaptive_optopatch_protocol_choices_js` | read | `controller.protocolChoices()`. Read on demand, never on the poll. |
| `get_adaptive_optopatch_spatial_preview_js` | read | `controller.spatialPreview(mode)` — canonical Blue/Orange mask outlines and 2P spiral geometry, as coordinates. Hardware-inert. |
| `get_adaptive_optopatch_waveform_preview_js` | read | `controller.waveformPreview()` — the commands the planning window plots, as samples. Hardware-inert. |
| `adaptive_optopatch_action_js` | write | One named action from the allowlist below, with the revision the caller was looking at. |

Every write goes through `adaptive_optopatch.apply_controller_action`, whose
`action_names()` is the complete list of what a frontend may invoke:

```text
load_reference_choice  load_snapshot_choice  load_protocol_choice
start_new_fov  save_fov
set_cell_eligibility  set_cell_blue_voltage
add_soma  update_soma  delete_soma
set_plan_parameter  apply_plan_draft
update_plan  run  stop_after_current
```

Each maps by an explicit `switch` to exactly one controller call. There is no
dynamic dispatch, and an action absent from the list is refused.

A request carries `expected_revision`; if the controller has moved on — because
the MATLAB GUI edited the same session — the action is refused with status
`stale_revision` and nothing is mutated. `stop_after_current` is exempt (a run
bumps the revision continuously) and is the only action accepted while an
acquisition is active.

Every reply, applied or refused, carries `controller.getState()` afterwards, so
a frontend replaces its view with the authoritative state either way rather than
guessing and waiting for a poll to repair it.

References and pulse protocols are chosen by a **stable id**, never by a path.
A choice_id that is a path resolves to nothing.

#### The unified Reference/FOV chooser

`referenceChoices()` lists everything a session can start a field of view from,
in one listing with two `kind`s:

| kind | What it is | What loading it does |
| --- | --- | --- |
| `snapshot` | A Luminos camera snap, `<stem>.mat` in `<datafolder>/Snaps`. | Canonical `loadSnapshot`. A **fresh** FOV: the picture, the camera identity, the crop, the DMD transforms recorded with the snap — and no cells. |
| `ao_fov` | A saved Adaptive Optopatch FOV, `<stem>_FOV###.mat` beside it. | Canonical `loadFov`. **Restores** soma geometry, stable cell identities, recording/stimulation decisions, Blue calibration and reference provenance. |

They are offered together because to an operator that is one question — which
field am I working on — and kept typed because they are not interchangeable: an
Adaptive Optopatch FOV is never read through the snapshot reader and never
reported as a camera snap. The listing groups each snapshot with the FOVs saved
from it, `fov.source_kind` says which kind the loaded reference came from, and
`list_snapshot_choices` excludes bundles so one never appears as an unreadable
snapshot.

Every candidate is opened through the reader that loading uses — the snapshot
reader for a snap, `load_fov_state` for a bundle — so `loadable` means "loading
this would succeed". The id is the file's stem, unique across both kinds because
a bundle's always ends in `_FOV###`; for a snapshot that is also what Luminos
calls it everywhere else (`Camera_Snap` writes `<stem>.tiff`, `<stem>.mat` and a
browser-visible `<stem>.png` from one stem, and the patterning image pickers
hand the same stem to `Load_Ref_Im_JS`).

#### Saving a FOV

`save_fov` carries no path and no name. The bundle goes beside the camera
snapshot the FOV descends from, at the next unused number:

```text
Snaps/120000ao_cam-OrcaFusion.mat          the camera snapshot
Snaps/120000ao_cam-OrcaFusion_FOV001.mat   saved once
Snaps/120000ao_cam-OrcaFusion_FOV002.mat   saved again
```

The number is one past the highest already present for that snapshot, checked
against the filesystem, so **nothing is ever replaced** — not an earlier bundle
and not the snapshot, which is the one file in a session that cannot be
regenerated. A FOV saved from `..._FOV001` becomes `..._FOV002`, not
`..._FOV001_FOV001`, because the name is derived from `reference.source_snapshot`
rather than from whatever file was last loaded. The bundle is the existing
schema-2 FOV state written by the existing `save_fov_state`; there is no second
persistence format.

#### New FOV

Historically an experimenter closed Adaptive Optopatch and reopened it between
fields of view. The useful property of that habit was not that it restarted
anything — it was that each new field began from a clean **experiment-specific**
state. A React session keeps one controller alive for hours, so that boundary is
an operation instead: `start_new_fov`, which reaches
`controller.startNewFov()` and nothing else.

```text
FOV A   load reference → draw cells → set Blue V → Update plan → Run
        New FOV
FOV B   load reference → draw cells → set Blue V → Update plan → Run
                                                   (same protocol, still loaded)
```

**Cleared** — everything whose meaning is "this biological field of view":

```text
the reference image, its metadata and which chooser entry is loaded
canonical soma geometry, stable cell ids and the next index
every per-cell decision, Blue calibration, note and QC record
the rasterised soma masks
the prepared plan, and with it the resolved schedule, the target bundle,
    the preflight result and the batch identity
the in-memory record of the previous run and its progress
```

**Kept** — everything whose meaning is "this rig" or "this session": the
Luminos session and its device bindings, every camera/DMD calibration and the
calibration identity machinery, the scanner calibration, the run root, the
snapshot and protocol roots, all editable plan parameters, and the **loaded
pulse protocol**. A protocol is a reusable experimental definition and names no
cell; what depends on the cells is its *resolution* against them, which lives in
the prepared plan and is discarded. So "same protocol, next field" stays one
step.

**Nothing on disk is touched.** Saved FOV bundles, archived run folders,
protocol files and calibration artifacts are left exactly as they are — only
the controller's live association with them is dropped. The field of view that
was cleared can be loaded again from its bundle.

It is refused while an acquisition is active (`legal_actions.start_new_fov` is
false and a direct request fails without mutating anything); an acquisition is
never implicitly stopped to change field, so stop-after-current comes first. A
plan that is prepared but has not run is deliberately abandoned — it describes
somata that are no longer under the objective.

Internally it is one of **three callers of one primitive**,
`clearFovOwnedState`. The other two are `adoptReference`, for a camera
snapshot, and `setFovState`, for a restored saved FOV. Replacing the field of
view therefore means the same thing however it happened, and each of the three
advances `fov.reference_revision` exactly once — which is the token every
frontend invalidates its FOV-scoped state on.

#### Per-cell Blue V

`set_cell_blue_voltage` is the same edit the MATLAB cell table makes, through
the same `controller.setCellBlueVoltage`: it writes `selected_blue_voltage_v`
in the canonical FOV cell record, validated to (0, 5] V. It is a stored
**calibration**, not a command source. `resolve_protocol` still owns
command-voltage precedence — `event > acquisition > protocol > fov_cell` — so a
protocol that names `command_voltage_v` is unaffected by it, and for `2p_spiral`
the tiers are narrowed to `event > acquisition > protocol` so a 488 nm
calibration can never become a Pockels command.

#### configure → Update plan → Run

The interface offers one workflow and three words. `state.plan_status` is the
controller's answer to what may be done next, and both the buttons and the
refusals come from it:

| `plan_status` | Meaning | Offered |
| --- | --- | --- |
| `not_ready` | Something required is missing — no FOV, no somata, no cell with Stim enabled, no protocol. `plan_readiness.blocking_issues` lists them. | neither |
| `update_required` | The experiment is describable, but nothing prepared matches it: either no plan has been prepared, or an execution input has moved since. | **Update plan** |
| `ready` | A prepared, immutable execution plan matches the current inputs. | **Run**, and Update plan as a re-prepare |
| `running` | An acquisition is in progress. | **Stop after current acquisition** |

**Update plan** is `freezeRun` — validate, resolve the protocol against this
FOV, build the targets, preflight, archive an immutable plan and make it
active — plus a record of the inputs it was built from. It is called *update*
rather than *upload* because it uploads nothing: no DMD pattern is programmed,
no scanner moves, no DAQ output is written. Hardware preparation still happens
inside the runners, unchanged.

**Run** executes the whole prepared plan — every acquisition of it — and
repeats it as many times as the plan was prepared for. There is no
experimenter-facing run-one-acquisition: to stimulate one cell, deselect Stim
on the others and update the plan, which makes what will run visible in the
summary beforehand. After a completed run with nothing changed the plan stays
`ready` and Run may be pressed again; it re-issues the same frozen definition
into a sibling run folder, which is what `startNewBatch` has always done
between repeats.

**Repeats** is the experimenter-facing name for `repeat_batch_count`: how many
times one press of Run performs the whole prepared experiment. The backend
semantics are unchanged — a batch has always been one complete pass over the
manifest, and `runAll` has always looped that many of them.

#### Plan staleness

A plan is out of date when an input that can change what executes has moved,
and only then. `controller.executionInputs()` enumerates them in named groups,
and `plan_readiness.stale_inputs` says which group moved:

| Group | What is in it |
| --- | --- |
| `reference` | fov_id, the snapshot it descends from, image size, reference revision |
| `somata` | canonical polygons and stable cell IDs |
| `cell_decisions` | per-cell Record, Stim and Blue V |
| `protocol` | the loaded definition itself, not its name |
| `spatial` | mode, microns/pixel, spiral radius and density, Orange expansion, Blue mask adjustment |
| `run_controls` | scanner velocity and acceleration limits, the two override permissions, and Repeats |

**The revision is not the test.** It advances for a status line, for a poll
that re-reads a run checkpoint and for saving a FOV, none of which can change
what would be acquired. Deliberately excluded from the fingerprint: status
text, the active run folder, the legacy timing defaults (`buildPlan` strips
them and every onset comes from the protocol), a cell's calibration history and
notes, and the live scanner calibration and OBIS power — those are hardware
readings rather than operator decisions, and the transform a frozen run will
execute is archived with it rather than re-read.

Read-only operations — the state poll, both previews, either listing, the
reference image, and Save FOV — leave a ready plan ready.

#### Reference identity: which field of view a frontend is looking at

`fov.reference_revision` is the controller's own answer to *which* reference
is loaded, not merely to *how many times* one has been. It is advanced by
`advanceReferenceIdentity`, reached from exactly two places — `adoptReference`
(a camera snapshot, or a reference installed directly) and `setFovState` (a
restored Adaptive Optopatch FOV) — and from nowhere else. Drawing, moving or
deleting a soma, changing a decision, preparing a plan and running one all
advance `revision` and leave it alone.

That distinction is load-bearing for any frontend that is not in this MATLAB
process, because **cell IDs are local to a field of view**. `cell_001` is
whichever soma was drawn first, so every FOV has one and they are different
neurons. When `reference_revision` moves:

- pixels a frontend is displaying are no longer this reference's, and it must
  stop treating them as editable — matching image dimensions prove nothing,
  since two FOVs on the same camera and crop have identical ones;
- uncommitted per-cell decisions held outside MATLAB are about other neurons
  and must be discarded rather than re-based;
- an interaction in progress — a polygon being drawn, a vertex being dragged
  — is about the previous picture and must be abandoned;
- the plan parameters `applyFovPlanParameters` restores from a bundle
  (`stimulation_mode`, `microns_per_pixel`, `spiral_radius_um`,
  `spiral_density_points_per_volt`, `orange_expansion_pixels`,
  `blue_mask_adjustment_pixels`) have been restated by the new reference, so
  uncommitted overrides of them are stale too. The rest are session-level and
  survive.

`referenceDisplayImageFor(n)` is the enforcement point on this side: it hands
back pixels only if `n` is still the loaded reference, and empty otherwise, so
a frontend can never attribute unverified pixels to a field of view. The React
side of the same contract is in `referenceIdentity.ts` and `planDraft.ts`.

#### Authoritative counts

`state.plan_summary` is computed from the prepared manifest, never in the
browser:

```text
stimulating_cell_count    cells that actually receive light, read off the
                          resolved schedules rather than off the checkboxes
acquisitions_per_repeat   manifest rows; build_manifest sets
                          one_acquisition_per_row
repeats                   from the prepared plan, not the editable field
total_acquisitions        acquisitions_per_repeat x repeats
light_event_count         illuminated events across the plan
```

An acquisition is not an event and neither is a cell: a two-cell screen with
five pulses each is 2 acquisitions and 10 events. `state.run_progress` counts
in acquisitions across every repeat, which is what `Acquisition 7 / 48` shows.

#### Gating

`runPreparedPlan` asks `assertRunnable` before it does anything, so a plan that
is absent, stale, unpreparable or already running is refused by the controller
itself. `run_next` and `run_all` are no longer endpoint actions — both used to
freeze a plan implicitly when none existed, which is precisely the hole this
closes. They remain controller methods for the MATLAB planning window, as do
`freeze_run`, `return_to_editing` and `start_new_batch`.

#### The two previews

Both are read-only and hardware-inert, and both are computed by the same
canonical code the MATLAB planning window's Preview button uses:

- **spatial** — `build_target_bundle` and `build_target_preview` for the masks
  (`apply_blue_mask_adjustment` for Blue, the bundle's expansion for Orange) and
  `generate_spiral_preview` for the 2P scan path. Returned as `bwboundaries`
  rings and spiral points in snapshot-intrinsic pixels, so a browser draws
  geometry MATLAB measured rather than eroding or spiralling anything itself.
  With a protocol loaded the geometry is the resolved acquisitions'
  (`source = "resolved_plan"`); without one it is the bundle's defaults.
- **waveform** — `build_2p_plan_preview` → `build_2p_trial_waveforms` for the
  galvo X/Y and Pockels commands, and `flatten_pulse_schedule` for the 1P mod488
  step trace and its per-event targets and voltages.

Neither programs a DMD, moves a scanner, opens a shutter or writes a DAQ output;
both resolve hardware with `ApplyCalibration=false`; and neither changes
controller state or bumps the revision. Each carries the revision it describes,
so a frontend drops an overlay that no longer matches rather than deciding for
itself which edits mattered. Orange illumination and the camera trigger are not
reported, because those are built against live devices at execution setup and a
preview does not manufacture stand-ins for them.

Still MATLAB-only, deliberately: **resuming a run** needs a run folder chosen on
the rig's filesystem and there is no MATLAB-owned listing of resumable runs yet;
`set_cell_calibration` writes a calibration snapshot and belongs with the
Blue-ramp review that measures it; clearing every soma and sending the Orange
mask are not on the list.

### Test 0: the interface reads controller state

Read-only, and it starts nothing. Run it before the acquisition tests below.

1. Start Luminos on the Virtual Upright as usual and open the interface.
2. Switch to the Adaptive Optopatch tab. It should show `Lifecycle: editing`,
   `Plan state: EDITABLE`, `Revision: 0`, no FOV and no protocol.
   - "This Luminos session has no Adaptive Optopatch controller" means the
     `addpath` above has not been run in this MATLAB process.
3. Leave the tab open for a minute. The revision must stay at 0: polling reads
   state and never changes it.
4. Open the planning GUI with `launch_adaptive_optopatch_gui(app)`. Confirm
   `gui.Controller == app.getAdaptiveOptopatchController()` is `true` - one
   controller, two views.
5. Load a reference FOV and draw a soma in the GUI. The tab's revision, cell
   count and FOV fields must follow within a second or two, without reloading
   the page.
6. Load a pulse protocol in the GUI. The tab's protocol panel must fill in.
7. Close the GUI. The tab keeps working and keeps showing the same state: the
   controller belongs to the Luminos session, not to the window.
8. Reopen the GUI. It attaches to the same controller, with the FOV, cells and
   protocol still there, and `app.getAdaptiveOptopatchController()` is
   unchanged.
9. Confirm nothing was triggered by any of the above: no camera snap, no DMD
   output, no change to the 488 modulator, no acquisition.

### Test 1: offline package tests

This test does not require Luminos or connected hardware:

```matlab
cd(packageRoot)
results = run_tests()
```

`run_tests()` runs everything, which is what commissioning needs. During
ordinary development it takes a tier instead:

| Command | What it runs | Roughly |
| --- | --- | --- |
| `run_tests("core")` | The controller and action contract, the plan and reference lifecycle, DMD targeting and ownership, waveform ownership, output suppression, modality isolation, stimulation accounting, safety cleanup, and one simulation smoke test. **Run this after a normal edit.** | 380 tests, ~80 s |
| `run_tests("extended")` | Simulated acquisitions, the frozen-run lifecycle, the constrained schedulers, 2P scanner and calibration, protocol generators, irradiance, offline analysis. | 194 tests, ~130 s |
| `run_tests("legacy")` | The MATLAB-only planning window, still supported. | 27 tests, ~12 s |
| `run_tests("performance")` | Waveform benchmarks, kept apart from correctness. | 3 tests, ~2 s |
| `run_tests("all")`, `run_tests()` | Everything. | 604 tests, ~200 s |

Every suite under `tests/` is assigned to exactly one tier by the manifest in
`run_tests.m`, and `run_tests` refuses to run if one is unassigned - so a new
suite cannot quietly never run.

The returned test table must contain no failed or incomplete tests, and
`run_tests` must return without an `assertSuccess` error. Do not proceed
otherwise. Save the complete test report or screenshot with the Git commit
identifier being tested:

```matlab
system("git rev-parse HEAD")
```

If the VU copy is not a Git checkout, record the commit identifier manually.

### Test 2: start Luminos and inspect synchronization

Start Luminos normally. Before any light-producing test:

- confirm both DAQs are present as the combined DAQ;
- confirm the DAQ is idle;
- use `Dev2/ai1` and `Dev2/ai2` in the active protocol when galvo feedback
  recording is desired.

Selecting `Internal Dev1`, selecting self-trigger and loading a waveform
protocol are no longer prerequisites for Adaptive Optopatch: it builds
`DAQ.global_props` itself from the rig profile, at `200 kHz` on
`Internal Dev1` with self-trigger and the declared `Dev1/PFI9` + `Dev2/PFI1`
start triggers and `Dev1/PFI12` -> `Dev2/PFI0` clock bridge. The galvo
calibration GUI below still uses whatever the Waveforms tab provides.

Run the read-only checker:

```matlab
report = verify_vu_setup(luminosApp)
```

Save or screenshot `report`. Before galvo calibration, a warning or failure
about a missing active galvo calibration is expected. Errors involving missing
Camera 1, combined DAQ, Chameleon scanner, `2P mod`, clock bridge, or trigger
configuration must be resolved before continuing.

### Test 3: blocked Camera 1/galvo calibration

```matlab
calibrationGui = launch_galvo_calibration_gui(luminosApp);
```

Use the defaults and:

1. Mechanically block the 2P beam.
2. Keep the Pockels command at `0 V`.
3. Preview the 3-by-3, +/-0.1 V grid.
4. Check **Blocked trajectory reviewed**.
5. Acquire the grid.

Spot detection is expected to fail with the beam blocked. Confirm instead that:

- Camera 1 acquired;
- the DAQs started together;
- no abrupt terminal galvo jump occurred;
- `2P mod` returned to `0 V`;
- Camera 1 ROI/binning/trigger settings were restored;
- the previous Luminos waveform was restored;
- the acquisition folder contains `galvo_calibration_plan.mat`.

Do not proceed to light if any restoration or motion check fails.

### Test 4: attenuated calibration and persistence

Use a uniform fluorescent sample, strong attenuation, and a low independently
tested Pockels voltage. Run the grid again with
**ARM attenuated calibration light** checked. Review every detected point,
reject or correct bad centroids, and refit.

Apply only a calibration for which both direct and leave-one-point-out RMSE
pass. Click **Apply accepted calibration**, then verify:

```matlab
[artifact,activeStatus] = ...
    adaptive_optopatch.get_active_galvo_calibration()
```

`activeStatus.found` should be true. Restart MATLAB and Luminos, restore the
package path and environment variable, then run:

```matlab
reloadStatus = ...
    adaptive_optopatch.load_active_galvo_calibration(luminosApp)
```

Both `reloadStatus.found` and `reloadStatus.applied` should be true, and the
calibration identifier should match the one that was accepted.

### Test 5: unified planning and blocked acquisition

Take a Camera 1 Snap in Luminos, then open the production app:

```matlab
app = launch_adaptive_optopatch_gui(luminosApp);
```

Load the Snap MAT file, draw one test soma, choose `2p_spiral`, load a protocol
with an explicit Pockels command, and preview the resolved spiral and parking
point. With the beam mechanically blocked, freeze and run one acquisition from
the unified app. Confirm synchronization, frame timing, bounded tracking,
terminal return, parking behavior, `2P mod = 0 V`, and settings restoration.
Preserve the run folder and its `adaptive_optopatch_2p_waveforms.mat` and
`output_data.mat` records.

### Test 6: attenuated target acquisition

Only after the blocked run passes, use a strongly attenuated fluorescent
sample and a protocol containing a low independently tested Pockels command.
Preview, freeze, and run one acquisition in the unified app. Verify that the
illuminated spiral lands on the selected Camera 1 target and that no light is
commanded during movement or parking.

## Workflow

### Experiment-day GUI

```matlab
packageRoot = "/path/to/adaptive-optopatch";
addpath(packageRoot)
app = launch_adaptive_optopatch_gui(luminosApp);
```

The normal experiment-day path is:

```text
Luminos running
    ↓
optional verify_vu_setup
    ↓
optional launch_galvo_calibration_gui
    ↓
launch_adaptive_optopatch_gui
```

The unified GUI reads live hardware state, manages canonical ROIs and FOV
state, resolves protocols, previews, freezes immutable run artifacts, and runs
or resumes both modalities. Pair review is optional offline analysis. Galvo
dynamics is a commissioning tool, and simulation is for development/testing.

In the Luminos React camera panel, click **Snap** for Camera 1 (`Orca Fusion`).
Luminos writes a timestamped TIFF and MAT pair into its `Snaps` folder. In the
Adaptive Optopatch GUI, select the MAT file; it contains the image together
with camera coordinates, binning, timestamp, and the current DMD transforms.
No reference acquisition, `output_data.mat`, or `frames1.bin` is required. Draw movable polygonal soma
ROIs, inspect edge/overlap QC, preview either 2P spiral footprints or eroded 1P
DMD masks, and save the reference model, target bundle, and randomized trial
manifest. Defaults produce one acquisition per neuron: one repeat and no null
trials. The unified GUI controls acquisition only after modality-specific
preflight.

After a preview is generated, **Hide target preview** and **Hide ROI polygons**
independently reveal the raw reference image. These controls only change what is
shown; they do not delete ROIs or alter the target and planning-bundle data.

The Blue adjustment is signed: positive values expand the soma mask, zero
leaves it unchanged, and negative values shrink it by the absolute pixel value.
Orange expansion is a separate nonnegative value. The combined Orange mask
contains every recording-enabled cell, including cells excluded from Blue
stimulation.
GUI-generated screens contain no null acquisitions; null rows remain available
through the programmatic manifest API when needed for specialized controls.

When saving, the GUI automatically creates a timestamped subfolder directly
beside the selected snapshot in the Luminos `Snaps` folder, such as
`adaptive_optopatch_pilotFov_20260715_143000`. There is no alternate save
destination. This keeps each plan with its source FOV while leaving the
`Snaps` folder root uncluttered.

Every new bundle also contains `planning_session.mat`, which stores the exact
polygon vertices and all editable GUI parameters. When a snapshot is loaded,
the GUI searches its `Snaps` folder for the newest compatible
bundle and restores its ROIs and parameters automatically. Only bundles using
this current planning-session format are considered.

For 2P targets, the dashed cyan circle is the requested footprint and the solid
cyan curve is a normalized preview generated with Luminos's own Fermat-spiral
equation. The exact number of turns depends on the radius after conversion to
scanner volts, so it is finalized by the calibrated live Luminos scanner.

The magenta point is the darkest valid cell-free parking region found outside
the target clearance zone but within two spiral diameters by default. A small
spatial average prevents isolated camera pixels from winning the search. The
dashed magenta segment shows the dark transition. After
previewing, the status panel reports double-spiral cycles per optical pulse when
the reference acquisition contains a nonidentity scanner calibration. Otherwise
it reports that exact cycle timing is pending calibration.

### Headless controller API

Every step below runs without opening a figure. `getState()` returns a plain
struct suitable for `jsonencode`; large artifacts (reference image, mask stacks,
targets, manifests) are fetched through their own accessors instead.

```matlab
controller = adaptive_optopatch.AdaptiveOptopatchController( ...
    "LuminosApp", luminosApp, "RunRoot", runRoot);

controller.loadSnapshot("/path/to/Snaps/143212pilot_fov.mat");
cellId = controller.addSomaPolygon([25 25; 40 25; 40 40; 25 40]);
controller.updateSomaPolygon(cellId, [26 25; 41 25; 41 40; 26 40]);
controller.setCellEligibility("cell_002", "StimulationEnabled", false);

controller.setPlanParameter("mode", "1p_dmd");
controller.setPlanParameter("blue_mask_adjustment_pixels", -1);
controller.loadProtocol("/path/to/pulse_protocol.mat");

paths = controller.freezeRun();     % archives the frozen run
run   = controller.runNext();       % or controller.runAll()
controller.stopAfterCurrent();
controller.returnToEditing();

state = controller.getState();      % revision, lifecycle, cells, legal actions

snaps    = controller.snapshotChoices();          % camera snaps, by id
controller.loadSnapshotChoice("143212pilot_cam-OrcaFusion");
choices  = controller.protocolChoices();          % what may be loaded, by id
protocol = controller.loadProtocolChoice("round_robin_seed_3001");
picture  = controller.referenceDisplayImage();    % uint8, for a view to paint
picture  = controller.referenceDisplayImageFor(n); % ...only if reference n is still loaded
```

`controller.StateChangedFcn` is called with no arguments after every state
change; the MATLAB GUI uses it to redraw itself.

A non-MATLAB frontend goes through one function rather than calling these
directly:

```matlab
response = adaptive_optopatch.apply_controller_action( ...
    controller, "add_soma", struct("vertices_xy", [25 25; 40 25; 40 40; 25 40]), ...
    controller.Revision);

response.ok        % false for a refusal, which is a result and not an exception
response.status    % applied | stale_revision | not_legal | validation_error | ...
response.message   % what to tell the operator
response.state     % controller.getState() afterwards, refused or not
```

`controller.ProtocolRoot` is the folder `protocolChoices()` offers from; empty
means `adaptive_optopatch.default_protocol_root()`, which is
`pulse-protocols/generated`. The folder of an already loaded protocol is always
included, so a protocol loaded from elsewhere stays selectable.

`controller.SnapshotRoot` is the same idea for `snapshotChoices()`; empty means
the attached Luminos session's own `<datafolder>/Snaps`, resolved by
`adaptive_optopatch.luminos_snapshot_root`. The folder of the currently loaded
snapshot is always included, so the reference in use stays visible even after
the Snaps folder rolls over to a new day.

### Programmatic API

```matlab
addpath('/path/to/adaptive_optopatch')

[referenceImage, info] = adaptive_optopatch.read_reference_snapshot( ...
    '/path/to/Snaps/143212pilot_fov.mat');
metadata = info.metadata;

% roiMasks is height x width x N logical, in frames1/camera-1 coordinates.
reference = adaptive_optopatch.create_reference_model( ...
    referenceImage, roiMasks, metadata, ...
    "MicronsPerPixel", 0.35, "FovId", "pilot_fov_01");

targets = adaptive_optopatch.build_target_bundle(reference, ...
    "SpiralRadiusUm", 6, "SpiralDensityPointsPerVolt", 10, ...
    "OrangeExpansionPixels", 2, "BlueMaskAdjustmentPixels", -1);

fov = adaptive_optopatch.create_fov_state(reference);
definition = adaptive_optopatch.generate_screen_protocol( ...
    "PulseCount", 200, "ModulatorVoltage", 1, "RandomSeed", 1);
guiDefaults = struct("command_voltage_v",1,"pulse_duration_s",0.005, ...
    "blue_mask_adjustment_pixels",-1,"orange_expansion_pixels",2, ...
    "spiral_radius_um",6,"spiral_density_points_per_volt",10);
[manifest,resolved] = adaptive_optopatch.build_manifest( ...
    reference,targets,definition,"Mode","2p_spiral", ...
    "FovState",fov,"GuiDefaults",guiDefaults);

adaptive_optopatch.save_bundle('/path/to/planning_output', ...
    reference, targets, manifest);
```

Each manifest row contains one complete realized acquisition schedule:
5 ms pulses by default, 45–55 ms end-to-start dark intervals, 100 ms pre/post
delays, and an automatically calculated acquisition duration.

Validate the complete screen without hardware:

```matlab
run = adaptive_optopatch.run_manifest(manifest, targets, ...
    "OutputDirectory", "/path/to/run_folder");
```

This writes a resumable `run_checkpoint.mat`. Staged blocked and attenuated 2P
tests are available after a valid camera/galvo calibration; unrestricted
experimental manifests remain locked pending commanded-versus-feedback
validation.

Inspect the first synchronized VU 2P acquisition without modifying it:

```matlab
report = adaptive_optopatch.inspect_vu_2p_acquisition( ...
    "D:\data\virtual_upright\20260728\1454092P_test");
```

The first-pass 2P module now generates its own camera-calibrated X/Y trajectories,
automatically retimes them to explicit velocity and acceleration ceilings,
creates minimum-jerk parking transitions, and produces a synchronized
`Dev1/ao3` Pockels waveform. It can inject these precomputed sample vectors into
the active Luminos configuration with
`adaptive_optopatch.build_luminos_2p_waveform_config`. The archived VU scanner
transform is rejected as out of range, so a new calibration must be fitted
before those vectors can be used on the rig.

## Rapid screen analysis

Once completed acquisition directories are entered in the run manifest:

```matlab
analysis = adaptive_optopatch.analyze_screen_run(run, reference, ...
    "BackgroundMode", "local_annulus", ...
    "MotionCorrection", "integer_translation", ...
    "PhotobleachCorrection", "none", ...
    "Direction", 1);
save("connectivity_analysis.mat","analysis","-v7.3")
```

Use an experimenter-defined background ROI instead:

```matlab
nullMask = adaptive_optopatch.draw_null_roi(reference.reference_image);
analysis = adaptive_optopatch.analyze_screen_run(run, reference, ...
    "BackgroundMode", "null_roi", "NullRoiMask", nullMask);
```

Review directed candidates manually:

```matlab
app = launch_pair_review_gui( ...
    "connectivity_analysis.mat", ...
    "/path/to/reference_model.mat");
```

## STF design

Create the initial single-pulse, 50 Hz, and 100 Hz conditions:

```matlab
conditions = adaptive_optopatch.default_stf_conditions( ...
    "RepeatsPerCondition", 100, ...
    "PulsesPerTrain", 5, ...
    "PulseDurationMs", 5, ...
    "ModulatorVoltage", 0);
```

Build the STF definition, then resolve it against the current FOV just like any
other protocol:

```matlab
definition = adaptive_optopatch.generate_stf_protocol(conditions, ...
    "EventDarkIntervalMs",[450 550], ...
    "EventOrder","randomized","RandomSeed",1001);
[stfManifest,resolved] = adaptive_optopatch.build_manifest( ...
    reference,targets,definition,"Mode","2p_spiral", ...
    "FovState",fov,"GuiDefaults",guiDefaults);
```

Each Stim-enabled source receives one acquisition containing the realized,
intermixed conditions. Frequencies above 100 Hz and overlapping pulses are
rejected. See `pulse-protocols/README.md` for schema fields, target policies,
scope rules, ordering semantics, and explicit multi-acquisition examples.

## Revisiting an archived FOV, STP and WPR presets

Manual path, with no registration, Cellpose or stage movement.

1. **Export once (offline).**
   `adaptive_optopatch.export_fov_reference_package(acquisitionDir, outDir)` resolves the frozen run from the record's `reference_model_path`. It writes a read-only package outside Git: the native snap, camera geometry, somata, IDs, flags, the archived Orange/Blue camera masks, and dilation QC. DMD-space masks are provenance only.
2. **Align (rig).** `adaptive_optopatch.align_previous_rois(ctl, packageFolder)` shows four views: old reference, today's snap, side by side, and a magenta/green blend.
   - Snap Orange at the acquisition crop, then use *Load newest snap*.
   - Set the global X/Y (px) and rotation (deg). +X moves right, +Y moves down, and + rotation is counter-clockwise on screen about the image centre. Previews are recomputed from the original polygons.
   - Then press *Apply to AO*, which calls `transferRoisFromPackage`.
   - Compatible grids map exactly (crop-origin offsets). A different camera or binning is refused.
   - Old IDs and Record flags are kept. Blue is enabled only for the cells chosen.
   - Edit single somata in the AO tab, then save the FOV. The transfer (ID map, edits, pairs, settings) is saved with it as `reference.source_roi_transfer`.
3. **Check masks.** `adaptive_optopatch.compare_revisit_footprints(ctl)` rebuilds Orange and Blue once from today's somata and compares them with history. It reports clipping and coverage of the candidate postsynaptic somata.
4. **STP.** `adaptive_optopatch.generate_stp_probe_protocol()` makes 5 blocks. Each block is 70 round-robin cycles of 5 × 20 ms at 20 Hz on one target, plus a 20 ms probe at 470 ms on the same cell at the same voltage, with a 550 ms trial interval. The protocol is executable (single-target DMD sequence).
5. **Cell selection.** `adaptive_optopatch.select_cells(ctl, Record="all", Stim=[...])` sets Record and Stim independently by cell ID, for example after a Cellpose-SAM import. STP takes explicit presynaptic IDs: `generate_stp_probe_protocol(TargetOrder=[...])`.
6. **WPR.**
   - Build the inputs, assign, and preview:
     - `in = adaptive_optopatch.wpr_inputs(ctl)`
     - `a = adaptive_optopatch.wpr_assign_populations(in)`
     - `adaptive_optopatch.render_wpr_preview(a, in)`
   - Then `adaptive_optopatch.generate_wpr_protocol(a, InductionVoltageV=..., PingVoltageV=...)` makes an executable protocol. Each pulse names a population mask in `mask_group` (A, B or AB), and `protocol.mask_groups` lists the members.
   - `build_dmd_sequence_plan` unions the members' adjusted Blue footprints per pulse, in the same way as `build_simultaneous_blue_mask`.
   - Update plan requires the Stim-enabled cells to be exactly A∪B.
   - `build_wpr_schedule` remains the offline dry run.
   - For the A-only/B-only rig check, use `generate_population_train_check_protocol`.

## Coordinate convention

Camera points are `[x y]`, with `x` indexing columns and `y` indexing rows of
`frames1.bin`. ROI masks are exactly the acquired camera ROI size. Do not
pre-warp masks into DMD or galvo coordinates. The live Luminos device applies
its current calibration, camera ROI offset, and binning.

Canonical soma vertices are snapshot/FOV intrinsic pixels: one-based, pixel
centres at integers, so the image spans `0.5 .. columns+0.5` in x and
`0.5 .. rows+0.5` in y. This is what `create_fov_geometry` documents, what
`poly2mask` assumes, and what every saved FOV holds.

A browser canvas that draws the reference image at its own origin works in the
same grid measured from the top-left corner and zero-based, so the only
conversion is half a pixel in each axis:

```text
canonical x = canvas x + 0.5        canvas x = canonical x - 0.5
canonical y = canvas y + 0.5        canvas y = canonical y - 0.5
```

Nothing else. No flip (row 1 is at the top in both), no transpose, no binning
factor, no crop origin, no camera transform — those are applied on this side
already, and applying any of them a second time in a frontend would put every
soma in the wrong place.

## Somata from a Luminos Cell Segmentation

The Luminos Cell Segmentation tab saves `<stem>_segmentation.mat` beside a
snap: a label image in that snap's pixels, plus the SHA-256 of the pixels it
was drawn on. When the loaded snapshot has one, the reference panel offers
**Load segmentation** (action `import_segmentation`, no payload;
`controller.importSegmentation()` headless):

- `read_cell_segmentation` refuses a file for other pixels (hash or size).
- `label_image_to_polygons` gives each label one polygon traced a sixth of a
  pixel inside its pixel edges, so `poly2mask` returns exactly the labelled
  pixels. Ids are `cell_<label>`. A label in several pieces keeps its
  largest piece and the status says so; holes are filled.
- Every soma, per-cell decision and Blue calibration is replaced (they are
  keyed by `cell_id`, and an imported `cell_002` is not the old one); the
  browser drops its per-cell draft for the same reason.
- `reference.source_segmentation` and `planning_session.source_segmentation`
  carry the file, its identity, `edited_in_ao` and the exact label image, so a
  run records the masks it was planned from.

Edits made later in the Cell Segmentation tab reach AO only by pressing
**Reload segmentation**. Without a segmentation nothing changes: somata are
drawn as before.

## Hardware ownership

Adaptive Optopatch owns the acquisition while one is running. Luminos supplies
the spatial state it is worth inheriting, and nothing else.

> **You do not need to load or configure a Waveforms protocol before running
> Adaptive Optopatch.**

> **Use the normal Camera tab to select the imaging ROI/FOV.**

| Setting | Owner |
| --- | --- |
| Camera ROI / FOV | Luminos Camera tab |
| Camera binning | Luminos Camera tab |
| Camera frame trigger | Adaptive Optopatch |
| Frame period | Adaptive Optopatch: `1.000 ms` |
| Frame count | Adaptive Optopatch |
| Camera acquisition exposure / readout mode | Adaptive Optopatch |
| DAQ rate | Adaptive Optopatch: `200 kHz` |
| DAQ clock, master and trigger topology | Adaptive Optopatch |
| DAQ output waveforms | Adaptive Optopatch |
| Blue DMD patterns | Adaptive Optopatch |
| Orange DMD recording mask | Adaptive Optopatch |
| Blue stimulation command | Adaptive Optopatch protocol |
| Orange recording power during acquisition | Adaptive Optopatch |
| Live-view orange power | ordinary Luminos control |
| DMD calibrations | active Luminos calibration |
| 2P galvo calibration | active or frozen AO calibration |

### What AO sets on the camera, and puts back

Four properties, for the length of an acquisition, captured before and
restored on success, on error, on abort and on Ctrl-C:

| Property | Acquisition value |
| --- | --- |
| `frametrigger_source` | `"DAQ"` |
| `daqtrig_period_ms` | `1.000` |
| `acquisition_exposuretime` | `0.001 s` |
| `frames_requested` | `ceil(duration / 1 ms)` |

`frametrigger_source = "DAQ"` is the whole readout-mode switch:
`Camera.set.frametrigger_source` calls `Set_Readout_Mode(1)`, which is
Hamamatsu external synchronous-triggered mode — one frame per trigger, each
frame ending when the next arrives. Trigger polarity, trigger overlap, readout
speed and acquisition mode have no MATLAB-side property and are not set.
The exposure equals the frame period because in that mode
`Camera.calculate_framerate` reads the exposure *as* the period between
triggers.

ROI, binning and field of view are never written.

### Choosing the orange recording voltage

AO drives `mod594` during its acquisitions, so it needs to be told what level
to drive it at. There is no default: zero would record a black movie and any
other guess would change photobleaching and signal-to-noise silently. The plan
stays `not_ready`, saying `Set the Orange recording voltage.`, until one is
set.

To choose it:

1. press **Show recording mask**, which projects the exact acquisition
   recording mask onto `DMD_Orange` through the same Orange calibration a run
   uses — and applies no power of its own;
2. tune the ordinary Luminos orange control while watching the live camera;
3. type the voltage you settled on into **Orange recording voltage**;
4. press **Clear recording mask**.

AO applies that value only while acquiring, and restores the live-view level
afterwards. Editing the field never changes the live view.

## Calibration ownership

### 1P spatial calibration

The `DMD_Blue` and `DMD_Orange` camera-to-DMD transforms are owned and applied
by Luminos, and both DMDs must be calibrated against the voltage camera in
Luminos before use. Adaptive Optopatch keeps its biological masks in
voltage-camera coordinates and hands those masks to Luminos; the calibration
active at execution is authoritative.

A recalibration made after a run was frozen is therefore used, not overridden:
it is Luminos's current estimate of how to realize the same camera-space
intent. Adaptive Optopatch does not gate on calibration drift, does not replay
an archived transform, and does not warp masks itself. A calibration Luminos
actually needs to project a mask is still required — `prepare_luminos_orange_mask`
refuses an uncalibrated `DMD_Orange`, and `resolve_luminos_1p_hardware` refuses
an uncalibrated `DMD_Blue`.

Each 1P run archives the calibration it used in `run.dmd_calibration` and in
the saved `adaptive_optopatch_record`: per DMD, the transform Luminos applied,
its DMD dimensions and reference-image geometry, and — for Blue, where the
plan carries a `planning_blue_dmd_transform` snapshot — whether the projection
changed between planning and execution. All of that is provenance.

### 2P spatial calibration

Adaptive Optopatch currently owns the camera-to-galvo calibration. The
calibration archived with the frozen run is what executes it, and a later
active-calibration change does not affect a frozen or resumed run.

### 2P stimulation voltage

The Pockels command must be supplied explicitly by the 2P protocol artifact,
at event, acquisition, or protocol scope. There is no GUI fallback and no
per-cell fallback; in particular `selected_blue_voltage_v` is a 488 nm
calibration and can never become a Chameleon command. A `2p_spiral` protocol
that omits its command is rejected before a plan can be frozen. Because
`command_voltage_v` is shared with 1P, note that for `2p_spiral` it *is* the
explicit Pockels command and is protocol-only.

## Safety checks

- Metadata must identify `Virtual_Upright`, voltage camera serial `001125`,
  and `DMD_Blue` unless overrides are explicitly supplied.
- Targets touching image edges are flagged. Blue-mask overlap with other
  somata is not a concept: it is neither computed nor flagged.
- Live adapter calls are dry-run by default.
- Before any output, execution requires the live voltage camera to acquire on
  the frozen reference grid (sensor origin, frame size, binning), the live
  waveform sample rate to be able to realize every frozen pulse and dark
  interval, and any externally triggered DMD advance schedule to respect the
  DMD's own reported minimum picture time.
- The 1P camera-to-DMD calibration Luminos applies, and for 2P the frozen
  galvo calibration, are archived with the run. A 1P calibration difference
  between planning and execution is provenance, not a gate.
- A `2p_spiral` protocol without an explicit Pockels command is rejected
  before freezing.
- A nonidentity scanner transform is required for 2P live configuration,
  unless `AllowIdentityScannerTransform=true` is explicitly supplied.
- Spiral density is expressed using Luminos's native `Points_Per_Volt` value.
  Fixed-repetition-rate mode must be disabled because it overrides density.

## Stimulation output ownership and accounting

Every physical output adaptive_optopatch is allowed to command on the
Virtual Upright is declared in one place,
`adaptive_optopatch.virtual_upright_stimulation_manifest`, with its
terminal, its rig aliases, its neutral value, where that neutral value was
declared, and who drives the line while an acquisition is armed. Neutral
values are read from the two rig safety profiles rather than restated, so
there is one declaration rather than a copy of one.

Terminal identity uses `adaptive_optopatch.canonical_terminal`, which is
Luminos's `DAQ.Same_Terminal` rule: aliases resolved case-insensitively,
then whitespace trimmed, slashes dropped and the rest lowercased. That is
what makes `DMD Trigger`, `Dev1/port0/line4` and `/DEV1/PORT0/LINE4` one
terminal. It is the only physical-terminal matching rule in the package.

Records adaptive_optopatch adds to `wfm_data` carry
`script_owner = "adaptive_optopatch"`, reusing Luminos's
`Append_Script_Waveform` convention, and are taken back out before each
build so a crashed run cannot leave a stimulation command on the DAQ.

Before any configuration is installed,
`adaptive_optopatch.account_stimulation_outputs` compiles it and classifies
each physical terminal as commanded, neutral, inherited non-stimulation,
expected Luminos infrastructure, or unaccounted. For AO-owned terminals the
neutral check is measured over every sample of the acquisition's own time
vector against the declared neutral, not inferred from the record. The
measured report is archived as `run.stimulation_accounting` and in each
acquisition's `adaptive_optopatch_record`.

The manifest declares AO ownership in two groups, because ownership and
stimulation are different claims:

- `manifest.outputs` — **AO-owned stimulation**: `mod488`, `shutter488`, the
  Blue DMD advance trigger, and the 2P Pockels and galvo outputs.
- `manifest.recording_illumination` — **AO-owned recording illumination**:
  `mod594` (buffered constant at the Orange recording voltage) and
  `shutter594` (imperative open/close). `stimulation_capable` is false for
  both: 594 nm is how the voltage indicator is read out, not something a
  protocol stimulates with. They are policed by the same one-runtime-owner
  rules as the stimulation group, because a second owner on the orange
  modulator corrupts a recording exactly as surely as one on `mod488`
  corrupts a stimulus.

`manifest.inherited` is now empty on the Virtual Upright. There is no terminal
on this rig whose waveform AO expects somebody else to have configured. The
Spinning Upright still inherits its `mod607` / `shutter607` pair, because its
camera is counter-triggered through a different path and nothing has been
checked on it.

Two kinds of finding are kept apart:

- **Violations** are what the code can prove unsafe — a record commanding
  an AO-owned stimulation terminal without AO's ownership tag, two records
  resolving to one AO-owned terminal, a buffered record on a line this
  modality drives imperatively, a camera-triggered record on a stimulation
  line. These fail validation under either policy.
- **Unaccounted terminals** are outputs nothing in the manifest describes.
  These are reported, warned about, surfaced in preflight advisories and
  archived, but under the current `report_only` policy they do not block.

`report_only` is the default on the real rig for Pass 3A. It is not a
permanent position: it is there so a VU session can discover the rig's
actual ambient configuration before the manifest is declared complete.
`fail_closed` is implemented and tested and is selected with
`StimulationAccountingPolicy="fail_closed"`.

### Report-only commissioning check on the VU

With Luminos running and no acquisition armed (a waveform protocol is no
longer required, though an ambient survey is more informative with whatever
the operator normally loads):

```matlab
app = <the running Rig_Control_App>;

% 1. The operator's own configuration, untouched. This is the one that
%    says what is really on the rig's outputs.
ambient = adaptive_optopatch.report_vu_stimulation_outputs(app);

% 2. What a prepared plan would install. Run from the planning GUI after
%    Update plan, or pass the modality explicitly.
onePhoton = adaptive_optopatch.report_vu_stimulation_outputs(app, ...
    "Modality", "1p_dmd");

save(fullfile(tempdir,"vu_stimulation_survey.mat"),"ambient","onePhoton");
```

The call reads the DAQ, evaluates waveform functions in memory and prints.
It arms nothing, writes no device, opens no shutter and starts no
acquisition.

Read the UNACCOUNTED section. These four are declared `unresolved` in the
manifest and must be classified from the rig before `fail_closed` is
sensible:

| output | terminal | what the rig file says |
| --- | --- | --- |
| `General Shutter` | `Dev1/port0/line5` | Declared `NI_DAQ_Shutter` with alias `General Shutter`. AO's own test fixtures have called this line an Orange DMD trigger, and the rig declares no trigger terminal for `DMD_Orange` at all. One reading is wrong. |
| `PMT Shutter` | `Dev2/ao2` | Declared `Voltage_Shutter`, off 0 V, on 0.7 V. Gates the PMT rather than the specimen, but it is an analog output on the galvo card with no AO-declared neutral. |
| `Shutter sensory` | `Dev1/port0/line2` | Declared `NI_DAQ_Shutter`. Named like a sensory-stimulation shutter, so it may be stimulation-capable. |
| Orange DMD advance | unknown | The rig file gives `DMD_Orange` no trigger terminal. If one exists physically, it is currently unaccounted. |

The survey also compares the live `DAQ.alias_list` against the one the
manifest transcribes and warns if they differ, since terminal identity
would then resolve differently on the rig than AO assumes.

## Current scope

This version provides one production acquisition GUI, exact screen and STF
schedules, resumable runs, canonical 1P/2P execution functions, streamed
raw-movie ROI extraction, optional integer rigid correction, background
subtraction, connectivity ranking, and manual pair review.

## Automated 1P DMD runner

The Virtual Upright 488-nm path is defined by
`adaptive_optopatch.virtual_upright_1p_profile`:

- spatial pattern: `DMD_Blue`;
- laser: OBIS `488` on `COM9`, declared maximum `0.055 W`;
- pulse modulation: `mod488` on `Dev1/ao2`, `0-5 V`;
- acquisition shutter: `shutter488` on `Dev1/port0/line0`;
- synchronized DAQs: clock bridge `Dev1/PFI12` to `Dev2/PFI0`, with
  device-local start triggers `Dev1/PFI9` and `Dev2/PFI1`;
- voltage camera: Camera 1 on Dev1 (its HSYNC remains available on `Dev1/PFI0`).

Use the Luminos `VU_MultiDAQ_Synchronization` branch (or its merged successor).
Start Luminos, load the desired waveform protocol in React, select either
`Internal Dev1` or `Internal Dev2` as the master clock, and select self-trigger.
The active protocol must contain a buffered channel on the selected master DAQ.
Leave the OBIS in the operating mode selected in Luminos, then use
`launch_adaptive_optopatch_gui(luminosApp)` to preview, freeze, and run the
resolved `1p_dmd` acquisition. Adaptive Optopatch records that live mode but
does not restrict or change it.

The runner inherits the active Luminos waveform rate, clock, trigger, DAQ-master
state, completion trigger, camera exposure/ROI/binning, and all waveform outputs
other than `mod488`. For each trial it:

1. validates the live devices, nonidentity DMD calibration, selected DAQ master,
   clock bridge, device-local triggers, OBIS interlock, power, and command
   limits, while recording the Luminos-owned OBIS operating mode;
2. transforms and writes the selected camera-coordinate mask through
   `DMD_Blue`;
3. replaces only the active `mod488` waveform with the manifest's exact pulse
   schedule and recalculates camera frame counts using Luminos `AutoN`;
4. opens `shutter488`, runs `Waveform_Camera_Sync_Acquisition`, and waits for
   Luminos completion;
5. appends `adaptive_optopatch_record` to `output_data.mat`, including pulse
   times, DAQ sample indices, the selected master/clock/trigger topology, the
   hardware profile, settings, target information, and expected frame mapping;
6. closes `shutter488`, writes `mod488 = 0 V`, blanks the DMD, checkpoints the
   manifest, and restores the original active Luminos waveform settings.

When a trial needs more than one Blue pattern, the ALP stack is armed in
`slave` mode and advanced by one external trigger per pulse. After the stack is
written, and before the DAQ waveform is built or the shutter opens, the runner
compares the frozen advance schedule with the DMD's own
`ALP_MIN_PICTURE_TIME` — the minimum time between the start of consecutive
pictures, which is the value Luminos programs into the sequence. A schedule
that would advance faster is rejected by naming the offending interval and its
two pulses; the frozen dark interval is never stretched to make it fit, so the
fix is to lengthen it in the protocol and freeze a new run. No timing constant
is assumed: if the device does not report the capability, the
`pattern_advance` record in the trial's target configuration says the interval
could not be validated.

Live output requires checking **ARM live 488 output** for every run. OBIS power
inherits its active value unless the override checkbox is selected. **Stop
after current** lets the current acquisition finish and clean up normally;
Luminos remains the emergency-abort interface.

Programmatic use is also available:

```matlab
run = adaptive_optopatch.run_manifest(manifest, targets, ...
    "App", luminosApp, ...
    "Live", true, ...
    "ConfirmLiveOutput", true, ...
    "OutputDirectory", planningBundleFolder);
```

The live path is implemented but has not yet been validated with light on the
VU. The first run should therefore use a low OBIS setpoint, a low mod488 command,
one acquisition (`Run next`), and a nonbiological fluorescent target.

## Local simulation / GUI development

The unified GUI can run against the local Luminos test backend through the same
interface used with real Luminos:

```matlab
packageRoot = "/path/to/adaptive-optopatch";
addpath(packageRoot)
luminosApp = simulatedLuminosApp( ...
    "CameraFrameRateHz",1000, ...
    "LaserPowerMw",20, ...
    "SimulationOutputRoot","/path/to/simulation_output");
app = launch_adaptive_optopatch_gui(luminosApp);
```

`simulatedLuminosApp(...)` is a convenience factory for the canonical packaged
`adaptive_optopatch.testing.make_simulated_luminos(...)` implementation.
Loading a Snap or saved FOV synchronizes only the simulated Camera 1 ROI and
binning to its reference metadata. Normal camera-geometry validation still
runs, so changing the simulated camera afterward exercises the same mismatch
failure as live hardware.

**SIMULATION MODE NEVER SENDS HARDWARE OUTPUT.** The class identity
`adaptive_optopatch.testing.SimulatedLuminosApp` is the only condition that
selects simulated acquisition. Parameter validation, target preparation,
protocol and waveform construction, previews, checkpoints, and runner logic
are the normal Adaptive Optopatch implementations. Device responses,
acquisition completion, `output_data.mat`, and 2P galvo feedback are synthetic.
Simulation folders are prefixed `SIMULATION_`; the unified GUI displays a red
`SIMULATION — NO HARDWARE OUTPUT` banner and includes `[SIMULATION]` in the title.

Simple validation-failure injection is available through
`MissingDevice`, `LaserInterlockEnabled`, `Modulator488Port`, and
`ValidDaqSync` options on `make_simulated_luminos`.

## Camera 1 / galvo calibration

Start Luminos, load a waveform protocol, select `Internal Dev1` and
self-trigger, and ensure the combined DAQ is idle. Then run:

```matlab
addpath("D:\path\to\adaptive_optopatch")
calibrationGui = launch_galvo_calibration_gui(luminosApp);
```

The tool finds Camera 1 by serial number `001125` and proposes a 768-by-768,
bin-1 ROI centered on its current ROI. First perform a no-light test:

1. Mechanically block the 2P beam.
2. Leave **Pockels (V)** at `0`.
3. Keep the initial 3-by-3, +/-0.1 V grid.
4. Click **Preview trajectory**.
5. Check **Blocked trajectory reviewed**.
6. Click **Acquire grid**.

This run is expected to fail spot detection; it tests synchronization, bounded
galvo motion, Camera 1 acquisition, cleanup, and setting restoration.

For illuminated calibration, use a uniform fluorescent sample and strong
attenuation. Enter a low tested Pockels voltage, check
**ARM attenuated calibration light**, and acquire again. The table contains
absolute Camera 1 sensor coordinates. Uncheck bad points or edit their
centroids, then click **Refit edited points**. Apply only a result that passes
both fit RMSE and leave-one-point-out RMSE; **Apply accepted calibration**
installs it in the live scanner object.

The acquisition folder contains `output_data.mat`, `frames1.bin`,
`galvo_calibration_plan.mat`, and `galvo_calibration_result.mat`.
`galvo_calibration_application.mat` is added after applying a transform. These
archive the exact commands, frame assignment, averaged spot images, detections,
transform, residuals, and held-out QC.

If the moving spot was visible but too few points passed detection, update the
package and reanalyze the existing acquisition without exposing the sample
again:

```matlab
calibrationFolder = "D:\path\to\the\galvo_calibration_acquisition";
savedPlan = load(fullfile(calibrationFolder,"galvo_calibration_plan.mat"));
calibration_result = ...
    adaptive_optopatch.analyze_galvo_calibration_acquisition( ...
    calibrationFolder,savedPlan.calibration_plan);
save(fullfile(calibrationFolder,"galvo_calibration_result.mat"), ...
    "calibration_result","-v7.3");
```

The detector subtracts the median stationary image across grid positions before
finding the moving spot. Inspect `calibration_result.points`, including
`detection_snr` and `use`, before applying the result.

Applying a passing calibration also creates a versioned rig-local artifact and
an `active_galvo_calibration.mat` pointer. By default these are stored under:

```matlab
fullfile(prefdir,"AdaptiveOptopatch","Virtual_Upright")
```

On the VU, set `ADAPTIVE_OPTOPATCH_CONFIG_ROOT` to a persistent local or server
configuration directory. The package appends `Virtual_Upright` automatically:

```matlab
setenv("ADAPTIVE_OPTOPATCH_CONFIG_ROOT", ...
    "Z:\Lab\Virtual_Upright\AdaptiveOptopatchConfig")
```

Put this command in the VU MATLAB `startup.m`, or define the environment
variable permanently in Windows, so it is present after restarting MATLAB.

`launch_adaptive_optopatch_gui(luminosApp)` reads the active pointer, validates the rig,
Camera 1 serial, scanner name/ports, transform direction, inverse mapping, and
held-out QC, and only then applies the transform to the live Luminos scanner.
A rejected artifact produces a warning and is not applied. The artifact
identity and contents are included in subsequent Luminos settings snapshots
and acquisition records.

To inspect the active calibration without changing Luminos:

```matlab
[artifact,status] = ...
    adaptive_optopatch.get_active_galvo_calibration();
```

To validate and apply it explicitly:

```matlab
status = adaptive_optopatch.load_active_galvo_calibration(luminosApp)
```

Check `status.found`, `status.applied`, `status.calibration_id`, and
`status.artifact_path`.

Camera 1 ROI, binning, trigger interval, and DAQ waveform settings are restored
after acquisition. Cleanup also commands `2P mod = 0 V`. The first VU run is
still an integration test: if its Camera object uses an unrecognized ROI setter,
the tool stops with `CameraRoiApiUnavailable` before starting acquisition.
If that happens, collect the live API information with:

```matlab
camera1 = luminosApp.getDevice("Camera","name","Orca Fusion");
methods(camera1)
```

Do not enable light until the blocked acquisition completes, the saved X/Y
waveforms have been inspected, `2P mod` returns to `0 V`, and the original
Camera 1 settings are restored.

### First VU calibration checklist

- [ ] Package folder added to the MATLAB path.
- [ ] `ADAPTIVE_OPTOPATCH_CONFIG_ROOT` points to the intended persistent store.
- [ ] Luminos uses the updated synchronized Dev1/Dev2 code.
- [ ] `Internal Dev1` and self-trigger are selected.
- [ ] Combined DAQ is idle before opening the calibration GUI.
- [ ] Uniform fluorescent calibration sample installed.
- [ ] Beam mechanically blocked for the first run.
- [ ] Pockels command left at `0 V` for the first run.
- [ ] Default 3-by-3, +/-0.1 V trajectory previewed.
- [ ] Blocked run completed and settings restoration confirmed.
- [ ] Illuminated run uses strong attenuation and a low tested Pockels voltage.
- [ ] Automatic detections inspected and bad points rejected or corrected.
- [ ] Direct and leave-one-out RMSE both pass.
- [ ] Accepted calibration applied and versioned artifact path recorded.
- [ ] A fresh MATLAB/Luminos session successfully reloads the active artifact.

## Staged 2P commissioning machinery

The production 2P experiment runs through `AdaptiveOptopatchApp`. The retained
`plan_staged_2p_execution`, `stage_2p_execution_protocol`,
`validate_2p_release_level`, and `run_2p_manifest` functions support explicit
programmatic commissioning and the unified execution path; they are not a
second production GUI. Blocked and attenuated modes select a subset of a frozen
schedule, while pilot modes run one target without a software pulse-count or
event-count ceiling.

A staged or pilot level never rewrites the frozen manifest. The manifest, its
per-trial resolved pulse schedules, output tags, and durations are archived
acquisition truth and are returned unchanged. Which subset runs now, and at
which command voltage, is execution state:

- `run.staging` records the release level, the selected trial, the executed
  event count, the output-tag suffix, and the command-voltage policy;
- `run.trials.executed_pulse_schedule{k}` holds the schedule that physically
  ran, beside the untouched `run.trials.pulse_schedule{k}`;
- `adaptive_optopatch_record` saves both `frozen_pulse_schedule` and the
  executed `pulse_schedule`;
- staged levels checkpoint to `run_2p_checkpoint_<level>.mat`, so a
  commissioning acquisition never marks an experimental trial complete in the
  run's own `run_2p_checkpoint.mat`.

The runner never designs an experiment. It executes the frozen schema-4
acquisition already archived in the bundle, so the release-level selector
chooses only how much of it runs:

- `blocked_test` and `attenuated_test` require a `connectivity_screen`
  acquisition and run the first **Test pulses** events of it.
- `pilot_single` runs the bundle's complete `connectivity_screen` acquisition.
- `pilot_mixed_trains` runs a bundle frozen from an `stf_mixed_conditions`
  protocol. Design that protocol in `pulse-protocols/` (repeats per condition,
  pulses per train, frequencies, dark intervals), load it in the unified GUI,
  and freeze a run; the earlier behavior, where the runner synthesized its own
  STF protocol from a **STF repeats/condition** field, has been removed because
  it bypassed the canonical protocol artifact.

If the bundle contains `reference_model.mat` with an archived scanner
calibration, both the preview and the acquisition use that frozen targeting
transform rather than whatever calibration is active now; the preview status
line reports which transform it drew.

Single-pulse and connectivity-screen pulse duration may be any positive number
of milliseconds; the earlier 5--10 ms software range has been removed. Train
protocols still reject pulse durations greater than or equal to their pulse
period because those commands would overlap (for example, 100 Hz requires a
duration below 10 ms).

For every active camera, the runner calculates `frames_requested` independently.
For a DAQ-triggered camera it first compares `1000/daqtrig_period_ms` with the
ROI/readout-dependent rate estimated by Luminos. Because Luminos notes that its
Fusion-camera formula is approximate, the guarded limit is 85% of that estimate.
An incompatible trigger period is rejected with the minimum acceptable period;
otherwise the count is `ceil(total_time * 1000 / daqtrig_period_ms)`. Cameras not
using DAQ frame triggering retain Luminos's `AutoN` behavior. The rate estimate,
guarded limit, calculation, and resulting frame count are archived in the trial's
`camera_frame_plan`.

If the configured DAQ cadence is known to be valid despite the approximate
Luminos estimate, check **Allow camera-rate override**. The runner then uses the
positive `daqtrig_period_ms` even when the ROI-dependent estimate is unavailable
or below the requested rate. The archived camera plan records
`rate_override_allowed` and `rate_override_used`. This does not change the
camera trigger waveform or guarantee that the camera accepts every trigger, so
written-frame counts and dropped-frame reports should still be checked.

The staged 2P runner rejects targets whose center, spiral boundary, or dark
parking point lies outside the convex hull of the accepted calibration spots by
default. **Allow calibration extrapolation** explicitly overrides this hull
check. It does not disable absolute voltage or motion limits.
Attenuated tests must illuminate far enough along the retimed path to reach at
least 95% of the requested spiral radius. Blocked tests may preview shorter
illumination because no light reaches the sample. Until the dedicated feedback
sweep replaces them, calibration and staged execution use manufacturer-derived
provisional caps of 1000 V/s and 6.0e6 V/s^2. These are rounded below the GVS002
small-angle envelope calculated from +/-0.2 degrees at 1 kHz and the inferred
0.8 V/degree input setting; they are not a measured thermal-duty limit.

For the first target acquisition:

1. Mechanically block the 2P beam.
2. Select `blocked_test`.
3. Leave **Test pulses** at `1`.
4. Leave **Pockels (V)** at `0`.
5. Click **Validate + preview** and inspect X, Y, and Pockels traces.
6. Arrange an oscilloscope measurement or include `Dev2/ai1` and `Dev2/ai2`
   in the active Luminos protocol for feedback recording.
7. Check **Blocked trajectory reviewed**.
8. Click **Run one test acquisition**.

`blocked_test` forces every Pockels sample to `0 V`, regardless of the planning
bundle or voltage field. It runs exactly one target acquisition.

After inspecting the blocked run, use a strongly attenuated fluorescent sample:

1. Select `attenuated_test`.
2. Use one pulse initially.
3. Enter a low tested positive Pockels voltage.
4. Preview the exact waveforms.
5. Check both **Blocked trajectory reviewed** and
   **ARM attenuated 2P output**.
6. Run one acquisition and confirm that the illuminated spiral lands at the
   selected Camera 1 target.

Attenuated and pilot modes remain limited to one target per runner invocation,
but have no pulse-count or event-count ceiling. Light-on modes require both
confirmation checkboxes and an explicit positive Pockels voltage, and retain all
camera-rate, motion, waveform, and cleanup checks. Full multi-target
`experimental` manifests are not exposed in this GUI; they require a separate
galvo hardware-validation record.

The Pockels voltage entered for `attenuated_test`, `pilot_single`, and
`pilot_mixed_trains` is the command those acquisitions physically execute at: it
replaces the frozen resolved command in the executed schedule and appears
verbatim in the saved Pockels waveform. It must lie within the declared 2P
modulator range. Because `blocked_test`, `experimental`, and `standard` do not
use it — they command `0 V` and the frozen resolved voltage respectively — a
positive Pockels override is rejected there instead of being silently discarded.

After the single- and ten-pulse attenuated tests pass, run the full screen
pilot:

1. Select `pilot_single`.
2. Enter the independently tested Pockels voltage.
3. Click **Validate + preview** and inspect the complete acquisition.
4. Check both confirmation boxes.
5. Run the one-target acquisition.

`pilot_single` runs every event of the frozen `connectivity_screen`
acquisition, so the **Test pulses** field is ignored; freeze a bundle from a
protocol with the intended pulse count instead.

For the mixed train pilot, freeze a run from an `stf_mixed_conditions` protocol
and select `pilot_mixed_trains`. **Test pulses** is ignored in this mode too.
During a train the galvos follow a continuous spiral while the Pockels waveform
gates the pulses; the scanner finishes its cycle and returns to the dark
parking point only after the train.

To deliberately target outside the accepted calibration hull, check **Allow
calibration extrapolation** before previewing. The preview displays a warning,
and the saved waveform summary records the failed coverage report together with
`extrapolation_allowed` and `extrapolation_used`. Absolute scanner-voltage
bounds, velocity limits, acceleration limits, spiral-radius checks, and parking
checks remain enforced.

Each successful test folder contains:

- the normal Luminos camera files and `output_data.mat`;
- `adaptive_optopatch_2p_waveforms.mat`, containing the exact X/Y/Pockels
  sample vectors actually sent to the waveform builder;
- `adaptive_optopatch_record` appended to `output_data.mat`, containing the
  release level, active calibration artifact, DAQ synchronization state,
  parking voltage, waveform summary, and expected Camera 1 frame mapping.

### Required VU validation sequence before experimental release

1. **Camera cadence with the final ROI.** Set Camera 1 to the intended ROI,
   synchronous DAQ triggering, and a conservative trigger period. Set the
   camera exposure field equal to that period because the current Luminos
   Fusion estimate reads that field. Verify that the runner accepts the rate,
   `frames_requested` equals the written-frame count (within one terminal
   frame), and the dropped-frame report is empty. Repeat with both cameras
   active if Camera 2 will be collected.
2. **Calibration coverage.** Acquire a blocked grid, then attenuated grid, wide
   enough to surround every soma spiral and its parking point. The target runner
   now rejects extrapolation. Inspect every detected grid point and the held-out
   residual before applying the calibration.
3. **Feedback wiring and axis identity.** Include finite AI channels for both
   feedback signals. The calibration archive now contains their raw samples and
   correlations with independently varying X and Y commands. Both axes must be
   present, non-flat, and strongly correlated with distinct commands. In the
   20260731 test, `Dev2/ai2` tracked X while `Dev2/ai1` was flat; resolve the Y
   connection before proceeding.
4. **Blocked motion at provisional limits.** With the beam mechanically blocked,
   run one target at 1000 V/s and 6.0e6 V/s^2. Confirm command bounds, smooth
   outbound/return motion, arrival at the parking point, and agreement of both
   feedback traces. Repeat for a target near each edge of the calibrated region.
5. **Replace provisional motion limits.** Confirm that the desired 5--10 ms
   pulses reach the requested radius. Change the manufacturer-derived caps only
   through a feedback-based characterization, checking tracking
   error, lag, overshoot, ringing, terminal return, and driver heating. Record
   the accepted velocity and acceleration in a hardware-validation artifact
   before changing the package caps.
6. **Single attenuated spiral.** At validated motion limits and low Pockels
   voltage, run one pulse. The runner requires illumination to reach at least
   95% of the requested radius. Confirm the camera signal is centered on the
   target and that feedback returns to the dark parking point.
7. **Multi-pulse attenuated timing.** Run 10 pulses with the intended end-to-start
   dark interval. Confirm every pulse in the camera data, pulse-to-frame mapping,
   no dropped frames, full parking between pulses, and no cumulative phase drift.
8. **Multiple target positions.** Repeat the attenuated test at the center and
   extremes of the FOV. Targeting error must remain inside the chosen tolerance
   without calibration extrapolation.

Do not create an unrestricted hardware-validation record until all eight checks
pass. Camera 2 must use a synchronized trigger if its frames need pulse-level
assignment; free-running or trigger-off data can only provide coarse monitoring.

### Automated blocked galvo-dynamics characterization

The dedicated runner tests smooth, finite single-axis sine bursts from low to
high acceleration demand. It forces the 2P modulator waveform to zero, removes
unrelated active AO/DO outputs, preserves finite AI feedback channels and DAQ
synchronization, analyzes every condition immediately, and stops before the next
condition if tracking fails. It never turns on calibration or stimulation light.

Prerequisites:

- mechanically block the laser;
- use the synchronized multi-DAQ Luminos branch with an unchanged master clock;
- add finite AI channels `Dev2/ai1` and `Dev2/ai2` to the active waveform;
- configure a camera ROI/trigger period that passes the camera-rate guard;
- verify that the galvo drivers use the expected position-output connections.

First run only the lowest-stress X/Y pair to identify wiring:

```matlab
addpath(fullfile(packageRoot,"tools","commissioning"))
result = run_galvo_dynamics_characterization(luminosApp, ...
    "AmplitudesV", 0.05, ...
    "FrequenciesHz", 25, ...
    "OutputDirectory", "D:\GalvoValidation\wiring_test", ...
    "ConfirmMechanicalBeamBlock", true, ...
    "ConfirmFeedbackWiring", true);
```

After both axes pass, run the bounded GVS002 sweep:

```matlab
result = run_galvo_dynamics_characterization(luminosApp, ...
    "AmplitudesV", [0.05 0.10 0.16 0.22], ...
    "FrequenciesHz", [25 50 100 200 400 600 800 1000], ...
    "Cycles", 20, "RampCycles", 2, ...
    "OutputDirectory", "D:\GalvoValidation\full_sweep", ...
    "ConfirmMechanicalBeamBlock", true, ...
    "ConfirmFeedbackWiring", true);
```

Amplitude is hard-limited to 0.25 V and frequency to 1 kHz. Conditions are
interleaved X then Y at each stress level. Each Luminos acquisition contains its
own `galvo_dynamics_record.mat`; the output directory contains a resumable-style
aggregate `galvo_dynamics_characterization.mat`. Default acceptance requires
absolute correlation at least 0.98, feedback gain within 15% of 0.625, normalized
RMS error at most 5%, lag at most 600 microseconds, and terminal return error at
most 5%. The automatically reported highest passing condition is a measured test
point, not yet the production limit; apply a margin and complete the repeated-duty
and thermal tests before updating the hardware profile.

On completion or error, cleanup commands `2P mod = 0 V`, restores the previous
Luminos waveform and camera frame settings, and resets active DAQ tasks after an
abort. A normal waveform ends at the selected dark parking point. An emergency
abort may necessarily stop the DAQ immediately rather than completing the
planned smooth return.

### Windows/R2023b installation check

The package uses platform-independent `fullfile` paths and contains no compiled
code; Luminos continues to supply its locally installed Windows MEX files and
hardware drivers. The package requires MATLAB and Image Processing Toolbox.
The full automated test suite is compatible with releases older and newer than
R2023b.

After adding the server folder to the VU MATLAB path, run the read-only checker
before enabling light:

```matlab
addpath('Z:\path\to\adaptive_optopatch')

report = verify_vu_setup( ...
    luminosApp, ...
    'Z:\path\to\adaptive_optopatch_fov_YYYYMMDD_HHMMSS');
```

Every live-related row should report `PASS`. The checker does not write a DMD
pattern, open a shutter, start the laser, or launch an acquisition. It verifies
the MATLAB release, Windows platform, toolbox and package paths, Luminos API,
live devices, DMD calibration, observed OBIS mode/interlock, Camera 1 HSYNC
timing, and the selected planning bundle.

### Whole-FOV simultaneous Blue ramp

`adaptive_optopatch.generate_whole_fov_ramp_protocol` creates one schema-4
acquisition with explicit ramp voltages. At Update Plan,
`simultaneous_stimulation_enabled_cells` freezes the Stim-enabled cells in FOV
order. Recording eligibility continues to control Orange independently.
Each canonical Blue ROI is adjusted independently, then the masks are unioned.
Preview, preflight, and execution use `build_simultaneous_blue_mask`.
The combined pattern is programmed once through the guarded static DMD adapter;
mod488 supplies all pulse timing and voltage, and DMD advance remains neutral.
No FLUT playlist is used. RampReviewApp remains a single-cell calibration UI.

Create a definition (edit settings at the top of the script):

```matlab
addpath(pwd) % From the adaptive-optopatch repository root
run(fullfile('pulse-protocols','create_whole_fov_ramp_protocol.m'))
```

Dry-run against your loaded `fov_state`, `targets`, and `gui_defaults`:

```matlab
definition = adaptive_optopatch.generate_whole_fov_ramp_protocol( ...
    [0.5 0.75 1.0 1.15 1.3], 'RepeatsPerVoltage', 10);
manifest = adaptive_optopatch.build_manifest(fov_state.reference, targets, ...
    definition, 'FovState', fov_state, 'GuiDefaults', gui_defaults, 'Mode', '1p_dmd');
report = adaptive_optopatch.preflight_trial(targets, manifest.trials(1,:));
assert(report.passed, strjoin(report.issues, newline));
dry_run = adaptive_optopatch.run_manifest(manifest, targets, ...
    'OutputDirectory', fullfile(tempdir, 'whole-fov-ramp-dry-run'));
```

The manifest reports `multiple`; the archived resolved schedule records exact
`simultaneous_target_cell_ids`, `simultaneous_target_indices`, resolution-time
eligibility, and the common Blue adjustment. Target configuration archives the
combined camera mask, static execution mode, programmed device-mask summary,
and DMD ownership fingerprint.
