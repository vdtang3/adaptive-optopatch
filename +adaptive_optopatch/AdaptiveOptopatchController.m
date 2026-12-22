classdef AdaptiveOptopatchController < handle
    %ADAPTIVEOPTOPATCHCONTROLLER UI-independent owner of Adaptive Optopatch session state.
    %   The controller holds every piece of mutable Adaptive Optopatch
    %   session state that an experiment depends on: the reference FOV,
    %   canonical soma geometry and stable cell identity, per-cell
    %   decisions, editable plan parameters, the loaded pulse protocol, the
    %   frozen run, and the run lifecycle. It can be created without a
    %   figure, so the same state is reachable from the MATLAB GUI and from
    %   a future non-MATLAB frontend.
    %
    %   The controller orchestrates existing package functions; it does not
    %   duplicate protocol resolution, DMD/FLUT planning, waveform
    %   generation, or acquisition execution. Graphics objects are views of
    %   this state and never the state itself.

    properties (SetAccess=private)
        %REVISION Monotonic counter bumped whenever getState() would change.
        Revision (1,1) double = 0
        %LIFECYCLESTATE Run lifecycle: EDITABLE, FROZEN, or RUNNING.
        LifecycleState (1,1) string = "EDITABLE"
        StopRequested (1,1) logical = false
        Status string = strings(0,1)
        OnePhotonProfile struct
        ScannerWarning (1,1) string = ""
        ReferenceImage = []
        ReferenceInfo struct = struct([])
        %REFERENCEREVISION Bumped whenever the displayed reference image changes.
        ReferenceRevision (1,1) double = 0
        %REFERENCESOURCEKIND Which of the two things the reference came from.
        %   "snapshot" for a fresh FOV read from a Luminos camera snap,
        %   "ao_fov" for a saved Adaptive Optopatch FOV whose cells and
        %   decisions were restored, "" before anything is loaded or when a
        %   reference was installed directly rather than from a file. A
        %   frontend needs this to say WHICH entry of the unified chooser is
        %   in use, and an AO FOV must never be reported as a camera snap.
        ReferenceSourceKind (1,1) string = ""
        %REFERENCESOURCEPATH The file the reference was loaded from.
        ReferenceSourcePath (1,1) string = ""
        %SEGMENTATIONSOURCE The Cell Segmentation file the somata came from.
        %   Empty unless importSegmentation set the somata. Holds the file,
        %   its identity and the exact label image used, so a run records
        %   the masks it was planned from even if the file is edited later
        %   (reference.source_segmentation). edited_in_ao turns true when a
        %   soma is then added, moved or deleted here.
        SegmentationSource struct = struct([])
        %ROITRANSFER Where today's somata came from when they were carried
        %   over from an archived FOV (transferRoisFromPackage): source
        %   package, grid mapping, global transform, source->current ID map,
        %   exclusions, per-cell edits since and candidate-pair status.
        %   Saved with the FOV as reference.source_roi_transfer.
        RoiTransfer struct = struct([])
        FovGeometry struct
        %CELLSTATE Per-cell decisions and calibration carried across edits.
        CellState struct = struct([])
        PlanParameters struct
        Protocol struct = struct([])
        ProtocolPath (1,1) string = ""
        ProtocolSummary struct = struct([])
        ActiveRunPlan struct = struct([])
        ActiveRunFolder (1,1) string = ""
        LastRun struct = struct([])
        EditableStateChanged (1,1) logical = true
        %RUNPROGRESS Where one press of Run has got to, across its repeats.
        %   Maintained by the repeat loop so progress is the controller's
        %   answer rather than something a view infers from a batch number
        %   that also advances for other reasons. Empty between runs.
        %
        %   IT NOW ALSO HOLDS THE WITHIN-BATCH COUNT. The repeat loop still
        %   sets repeat_index/repeat_count/acquisitions_per_repeat; the
        %   runner's ProgressFcn fills in completed_in_batch and which
        %   acquisition is in flight, through applyRunnerProgress. Before
        %   that, the only record of "4 of 10" was the checkpoint file, so
        %   answering it meant a load() of a -v7.3 MAT holding every trial's
        %   settings snapshot - once per poll, three times per getState.
        RunProgress struct = struct([])
    end

    properties
        %STATECHANGEDFCN Called with no arguments after every state change.
        %   One callback, not an observer framework: the MATLAB GUI uses it
        %   to redraw itself from getState().
        StateChangedFcn = []
        %PROGRESSCHANGEDFCN Called with one small progress record during a run.
        %   A SECOND callback rather than a second caller of the first one,
        %   and that is the whole point. StateChangedFcn is a single property
        %   that the MATLAB planning window assigns in its constructor, so
        %   whoever assigns it last owns it - Luminos installing its own would
        %   silently stop that window refreshing. This is a separate property
        %   with a separate audience, so the two observers coexist.
        %
        %   It is also a different SIZE of answer. StateChangedFcn's audience
        %   responds by calling getState(), which walks the manifest twice and
        %   reads the run checkpoint; doing that after every acquisition would
        %   make watching a run more expensive than running it. What arrives
        %   here is progressSnapshot() - counts and identity, nothing derived
        %   from a manifest and nothing read from disk.
        ProgressChangedFcn = []
        RunRoot (1,1) string = ""
        %SNAPSHOTROOT Folder snapshotChoices() offers camera snapshots from.
        %   Empty means the attached Luminos session's own Snaps folder, which
        %   is where Camera_Snap writes. A session that keeps snapshots
        %   elsewhere sets this once; no frontend ever names a folder.
        SnapshotRoot (1,1) string = ""
        %PROTOCOLROOT Folder protocolChoices() offers protocols from.
        %   Empty means adaptive_optopatch.default_protocol_root(), which is
        %   where the generators under pulse-protocols/ write. A session that
        %   keeps its protocols elsewhere sets this once; no frontend ever
        %   names a folder.
        ProtocolRoot (1,1) string = ""
    end

    properties (SetAccess=private, GetAccess=protected)
        %CELLSUMMARYCACHE summarize_soma_geometry for the current FovGeometry.
        %   Rasterises every soma over the whole reference image and computes
        %   their overlap, so it is the most expensive derived value the
        %   controller holds and is discarded ONLY when a polygon moves - see
        %   setCellEligibility for the decisions that deliberately do not
        %   discard it.
        %
        %   Readable by a subclass so that a test double can assert which
        %   edits keep it. It is not public: nothing outside the class
        %   hierarchy has any business reading a cache.
        CellSummaryCache = []

        %CELLSUMMARYCOMPUTATIONS How many times the masks have been rasterised.
        %   The only way to tell a cache that was KEPT from one that was
        %   discarded and rebuilt: both produce identical numbers, and the
        %   reply to every action reads the state afterwards and so re-warms
        %   whatever was thrown away. Counted rather than timed so the
        %   property is checkable rather than merely probable.
        CellSummaryComputations (1,1) double = 0
    end

    properties (Access=private)
        LuminosApp = []
        %PROTOCOLCHOICECACHE The listing loadProtocolChoice resolves against.
        ProtocolChoiceCache = []
        %SNAPSHOTCHOICECACHE The listing loadSnapshotChoice resolves against.
        SnapshotChoiceCache = []
        %REFERENCECHOICECACHE The listing loadReferenceChoice resolves against.
        ReferenceChoiceCache = []
        %RECORDINGMASKPREVIEW What DMD_Orange is currently showing, if anything.
        %   Empty means no preview is projected. Holds the configuration
        %   prepare_luminos_orange_mask returned and the DMD ownership
        %   claim, so clearRecordingMask can release exactly what
        %   showRecordingMask took.
        RecordingMaskPreview = struct([])
    end

    methods
        function controller=AdaptiveOptopatchController(options)
            arguments
                options.LuminosApp = []
                options.RunRoot (1,1) string = ""
            end
            controller.LuminosApp=options.LuminosApp;
            controller.OnePhotonProfile=adaptive_optopatch.one_photon_profile_for_rig( ...
                options.LuminosApp);
            controller.RunRoot=options.RunRoot;
            controller.FovGeometry=adaptive_optopatch.create_fov_geometry();
            controller.PlanParameters=default_plan_parameters();
            % A NEW plan starts in a mode the rig can deliver. The Spinning
            % Upright has no 2P path, so it starts in 1P DMD; a saved FOV
            % still brings its own mode with it (setFovState), and buildPlan
            % says plainly when that mode does not apply here.
            if ~rig_has_two_photon_path(controller.OnePhotonProfile)
                controller.PlanParameters.stimulation_mode="1p_dmd";
            end
            controller.Status=["Ready. In Luminos, click Snap for "+ ...
                controller.OnePhotonProfile.camera.name+"."; ...
                "Then load its MAT file from the Luminos Snaps folder."];
        end

        function state=getState(controller)
            %GETSTATE Lightweight, jsonencode-ready snapshot of AO state.
            %   Reference images, ROI masks, targets, waveforms, and frozen
            %   manifests are deliberately excluded; they are fetched
            %   through their own accessors when a view actually needs them.
            state=struct;
            state.schema_version="1.0.0";
            state.revision=controller.Revision;
            state.lifecycle=controller.lifecycle();
            state.plan_state=controller.LifecycleState;
            state.editable_state_changed=controller.EditableStateChanged;
            state.stop_after_current_requested=controller.StopRequested;
            state.status=controller.Status;
            state.scanner_warning=controller.ScannerWarning;
            state.fov=controller.fovSummary();
            state.cells=controller.cellRows();
            state.soma_polygons=controller.FovGeometry.polygons;
            state.protocol=controller.protocolState();
            state.plan_parameters=controller.PlanParameters;
            % READ ONCE, SHARED THREE WAYS. activeRunSummary, runProgress
            % and legalActions->startNewBatchEnabled each used to call
            % currentBatchTrials for themselves, so a single poll load()ed
            % the run checkpoint three times - a -v7.3 MAT holding every
            % trial's settings snapshot, preflight report and executed
            % schedule, once a second behind every mounted tab. The answer
            % cannot change within one getState, so it is worked out once.
            trials=controller.currentBatchTrials();
            state.active_run=controller.activeRunSummary(trials);
            % The experimenter-facing lifecycle: one word for what may be
            % done next, why, what the prepared plan would do, and how far
            % a run has got. All four are the controller's answers.
            % COMPUTED ONCE AND SHARED. planStatus, planReadiness and
            % legalActions all answer from the same two derived values -
            % which groups of execution inputs the prepared plan predates,
            % and the status that follows from them - and planSummary is
            % read by both the summary and the progress. Asked separately,
            % that rebuilt the whole execution-input struct and re-walked
            % every manifest trial three and two times respectively, on
            % every poll and behind every action. Nothing about the answers
            % changes; only how many times they are worked out.
            stale=controller.stalePlanInputs();
            status=controller.planStatus(stale);
            summary=controller.planSummary();
            state.plan_status=status;
            state.plan_readiness=controller.planReadiness(status,stale);
            state.plan_summary=summary;
            state.run_progress=controller.runProgress(summary,trials);
            state.hardware_ownership=controller.hardwareOwnership();
            state.recording_mask_preview=controller.recordingMaskPreviewState();
            state.legal_actions=controller.legalActions(status,trials);
        end

        function value=hardwareOwnership(controller)
            %HARDWAREOWNERSHIP What AO controls, and what it takes from Luminos.
            %   Answered by the controller rather than written into a
            %   frontend, so the panel an operator reads cannot drift from
            %   what the runner will actually do. Everything below is read
            %   from the live rig profile and the live camera; nothing is
            %   a literal in an interface.
            profile=controller.OnePhotonProfile;
            cadence=adaptive_optopatch.camera_cadence_for_profile(profile);
            value=struct("schema_version","1.0.0");
            value.camera_name=string(profile.camera.name);
            value.owns_camera_timing=cadence.declared;
            value.frame_period_ms=cadence.frame_period_ms;
            value.frame_rate_hz=cadence.frame_rate_hz;
            value.acquisition_exposure_s=cadence.acquisition_exposure_s;
            value.frame_trigger_source=cadence.frame_trigger_source;
            % owns_daq_timing is the same opt-in the resolver and the
            % runner read: a rig whose profile declares no acquisition rate
            % still takes its timing from the Waveforms tab, and the panel
            % says so rather than showing a rate AO would not impose.
            value.owns_daq_timing=isfield(profile.daq,"sample_rate_hz");
            value.sample_rate_hz=NaN;
            if value.owns_daq_timing
                value.sample_rate_hz=double(profile.daq.sample_rate_hz);
            end
            value.clock_source=string(profile.daq.default_clock);
            value.daq_master=logical(profile.daq.requires_self_trigger);
            value.start_triggers=reshape(string(profile.daq.default_trigger),1,[]);
            value.clock_bridge=reshape(string(profile.daq.clock_bridge),1,[]);
            value.owns_orange_illumination=isfield(profile,"orange_modulator");
            value.orange_modulator_name="";
            value.orange_minimum_v=NaN;
            value.orange_maximum_v=NaN;
            if value.owns_orange_illumination
                value.orange_modulator_name=string(profile.orange_modulator.name);
                value.orange_minimum_v=double(profile.orange_modulator.minimum_v);
                value.orange_maximum_v=double(profile.orange_modulator.maximum_v);
            end
            % THE INHERITED HALF. The live camera's ROI as Luminos reports
            % it - [left width top height] on the sensor, which is the
            % ordering Camera.roiJS and Camera.Get_ROI use - plus the
            % binning, because the two together are what the reference
            % geometry is expressed in. Read from the device, so the panel
            % shows what is actually selected rather than what was selected
            % when the FOV was loaded.
            value.camera_roi=double.empty(1,0);
            value.camera_roi_order=["left","width","top","height"];
            value.camera_bin=NaN;
            value.camera_state_readable=false;
            try
                camera=controller.voltageCameraDevice();
                value.camera_roi=reshape(double(camera.ROI),1,[]);
                value.camera_bin=double(camera.bin);
                value.camera_state_readable=true;
            catch
            end
            value.requires_waveforms_protocol=~value.owns_daq_timing;
            value.notes=[ ...
                "Adaptive Optopatch controls acquisition timing, " + ...
                    "synchronized DAQ waveforms, stimulation outputs, DMD " + ...
                    "patterns and orange recording illumination during " + ...
                    "acquisition."; ...
                "Inherited from Luminos: the current camera ROI/FOV and " + ...
                    "the active spatial calibrations."; ...
                "Choose the ROI/FOV in the Camera tab. No Waveforms " + ...
                    "protocol needs to be loaded."];
        end

        function value=recordingMaskPreviewState(controller)
            %RECORDINGMASKPREVIEWSTATE Whether a mask is projected, and of what.
            %   Deliberately small, and deliberately carries no mask image:
            %   the operator looks at the projection through the live
            %   camera, which is the whole point of it, so a copy of the
            %   pattern on the wire would be a second rendering of
            %   something they are already looking at.
            preview=controller.RecordingMaskPreview;
            value=struct("schema_version","1.0.0","active",false, ...
                "dmd_name","","recording_cell_ids",strings(0,1), ...
                "recording_cell_count",0,"shown_at","", ...
                "applies_recording_voltage",false);
            if isempty(preview), return; end
            value.active=true;
            value.dmd_name=preview.dmd_name;
            value.recording_cell_ids=reshape(string(preview.recording_cell_ids),[],1);
            value.recording_cell_count=double(preview.recording_cell_count);
            value.shown_at=preview.shown_at;
        end

        function camera=voltageCameraDevice(controller)
            %VOLTAGECAMERADEVICE The live voltage camera, by its declared serial.
            %   The same identification resolve_luminos_1p_hardware makes,
            %   so the ROI the panel reports is the ROI the acquisition
            %   will record through.
            cameras=controller.LuminosApp.getDevice("Camera");
            wanted=string(controller.OnePhotonProfile.camera.serial);
            for k=1:numel(cameras)
                serial=strip(erase(string(cameras(k).cam_id),"S/N: "));
                if serial==wanted, camera=cameras(k); return; end
            end
            error("adaptive_optopatch:VoltageCameraNotFound", ...
                "Voltage camera serial %s is not present in the live rig.",wanted);
        end

        function value=lifecycle(controller)
            %LIFECYCLE Explicit lifecycle name for frontends.
            %   RUNNING splits into running and stopping_after_current so a
            %   frontend never has to infer a pending stop from a button.
            switch controller.LifecycleState
                case "FROZEN", value="frozen";
                case "RUNNING"
                    value=ternary(controller.StopRequested, ...
                        "stopping_after_current","running");
                otherwise, value="editing";
            end
        end

        function actions=legalActions(controller,status,trials)
            %LEGALACTIONS Which operations the backend will currently accept.
            %   `update_plan` and `run` are the experimenter-facing pair and
            %   are answered by planStatus, which is the authority both the
            %   controller's own guards and the action endpoint use. A
            %   frontend renders these; it never works them out for itself,
            %   and a request that ignores them is refused anyway.
            %
            %   `start_new_fov` is the FOV/session boundary - see
            %   startNewFov. It is false only during an acquisition.
            %
            %   `freeze_run`, `return_to_editing` and `start_new_batch`
            %   remain because the MATLAB planning window still offers them
            %   as separate controls. They are internal machinery now: no
            %   action endpoint reaches them, and `update_plan` is the one
            %   name for preparing a plan.
            arguments
                controller
                % Passed in by getState, which has already worked it out.
                status (1,1) string = controller.planStatus()
                % Likewise the current batch's trials, so that asking
                % whether a new batch may be started does not re-read the
                % checkpoint this poll has already read.
                trials = []
            end
            editing=controller.LifecycleState~="RUNNING";
            hasFov=~isempty(controller.ReferenceImage);
            hasCells=~isempty(controller.FovGeometry.polygons);
            % start_new_fov is legal whenever no acquisition holds the
            % session, INCLUDING when nothing is loaded: starting a new FOV
            % from an empty one is a harmless no-op, and making it
            % conditional would only give a frontend a second rule to get
            % wrong. False during a run, which is the whole of the guard -
            % an acquisition is never implicitly stopped to change field.
            actions=struct( ...
                "edit_cells",editing && hasFov, ...
                "edit_plan_parameters",editing, ...
                "load_protocol",editing, ...
                "load_fov",editing, ...
                "save_fov",editing && hasFov, ...
                "start_new_fov",editing, ...
                "update_plan",status=="update_required" || status=="ready", ...
                "run",status=="ready", ...
                "freeze_run",editing && hasFov && hasCells && ...
                    ~isempty(controller.Protocol), ...
                "stop_after_current",controller.LifecycleState=="RUNNING" && ...
                    ~controller.StopRequested, ...
                "return_to_editing",controller.returnToEditingEnabled(), ...
                "start_new_batch",controller.startNewBatchEnabled(trials), ...
                ... % The recording-mask preview needs a field of view and
                ... % at least one soma, because the mask IS the somata;
                ... % there is nothing to project before then. Clearing is
                ... % offered only while something is projected, so the
                ... % control reads as one button that changes its label
                ... % rather than two that are sometimes both live.
                "show_recording_mask",editing && hasFov && hasCells && ...
                    isempty(controller.RecordingMaskPreview), ...
                "clear_recording_mask",~isempty(controller.RecordingMaskPreview), ...
                "resume_run",editing);
        end

        % ---------------------------------------------------------------
        % The experimenter-facing plan lifecycle
        % ---------------------------------------------------------------
        function inputs=executionInputs(controller)
            %EXECUTIONINPUTS Exactly the state a prepared plan is built from.
            %   THE LIST IS EXPLICIT ON PURPOSE. Revision is bumped by
            %   everything - a status line, a poll that re-reads a
            %   checkpoint, saving a FOV - and equating it with plan
            %   validity would make the plan look stale for reasons that
            %   cannot change what executes. What can change what executes
            %   is enumerated here, grouped so that a stale plan can say
            %   WHICH group moved.
            %
            %   Audited against buildPlan():
            %
            %     reference       create_reference_model reads the image,
            %                     the camera identity and the crop.
            %     somata          canonical polygons and stable IDs are
            %                     rasterised into the ROI masks.
            %     cell_decisions  stimulation_enabled selects targets (a
            %                     deselected cell drops its acquisition),
            %                     recording_enabled selects the Orange
            %                     mask, and selected_blue_voltage_v is the
            %                     resolver's fov_cell tier.
            %     protocol        the definition itself, not its name: two
            %                     files can share a protocol_id.
            %     spatial         the plan parameters build_target_bundle
            %                     and create_reference_model consume.
            %     run_controls    what captureRunControls archives and
            %                     frozen_run_controls restores at
            %                     execution, including how many repeats one
            %                     press of Run performs.
            %
            %   Deliberately absent: status text, the loaded run folder,
            %   the reference display stretch, the legacy timing defaults
            %   (buildPlan strips them from the session and every onset
            %   comes from the protocol), and the live scanner calibration
            %   and OBIS power - those are hardware readings rather than
            %   operator decisions, and the transform a frozen run will
            %   execute is archived with it rather than re-read.
            parameters=controller.PlanParameters;
            rows=controller.cellRows();

            inputs=struct("schema_version","1.0.0");
            inputs.reference=struct( ...
                "fov_id",info_string(controller.ReferenceInfo,"snapshot_name"), ...
                "snapshot_path",info_string(controller.ReferenceInfo,"snapshot_path"), ...
                "image_size",controller.referenceImageSize(), ...
                "reference_revision",controller.ReferenceRevision);

            somata=struct("cell_ids",reshape(controller.FovGeometry.cell_ids,[],1));
            somata.polygons=reshape(controller.FovGeometry.polygons,[],1);
            inputs.somata=somata;

            % The three decisions, and nothing else from the cell record:
            % calibration history, notes and acquisition provenance travel
            % with a cell but cannot change what executes, and including
            % them would let saving a FOV stale the plan.
            inputs.cell_decisions=struct( ...
                "cell_ids",reshape([rows.cell_id],[],1), ...
                "recording_enabled",reshape([rows.recording_enabled],[],1), ...
                "stimulation_enabled",reshape([rows.stimulation_enabled],[],1), ...
                "selected_blue_voltage_v", ...
                    reshape([rows.selected_blue_voltage_v],[],1));

            inputs.protocol=struct("path",controller.ProtocolPath);
            inputs.protocol.definition=controller.Protocol;

            inputs.spatial=struct( ...
                "microns_per_pixel",parameters.microns_per_pixel, ...
                "spiral_radius_um",parameters.spiral_radius_um, ...
                "spiral_density_points_per_volt", ...
                    parameters.spiral_density_points_per_volt, ...
                "orange_expansion_pixels",parameters.orange_expansion_pixels, ...
                "blue_mask_adjustment_pixels", ...
                    parameters.blue_mask_adjustment_pixels);

            % Observed rather than chosen: the laser power is archived for
            % provenance and must not make a plan look out of date when the
            % laser drifts, so it is excluded here. Asked NOT to be measured
            % rather than measured and then discarded - this runs on every
            % poll and every action, and the measurement is a device query.
            inputs.run_controls=controller.captureRunControls( ...
                "IncludeObservedPower",false);
            inputs.run_controls=rmfield(inputs.run_controls, ...
                "active_obis_power_w");
        end

        function issues=planBlockingIssues(controller)
            %PLANBLOCKINGISSUES Why no plan could be prepared at all.
            %   The structural prerequisites of buildPlan, in the order an
            %   operator meets them. Anything subtler than these is left to
            %   updatePlan's own validation, which reports the canonical
            %   message rather than a second opinion about it.
            issues=strings(0,1);
            if isempty(controller.ReferenceImage)
                issues(end+1,1)="Load a reference FOV.";
            end
            if isempty(controller.FovGeometry.polygons)
                issues(end+1,1)="Draw at least one soma.";
            elseif ~any([controller.cellRows().stimulation_enabled])
                % NoAcceptedTargets otherwise, at resolution time. A blanket
                % acquisition needs them too: its blanket is their union.
                issues(end+1,1)= ...
                    "Enable Stim on at least one cell.";
            end
            if isempty(controller.Protocol)
                issues(end+1,1)="Load a pulse protocol.";
            end
            % Only on a rig that declares the orange path. Elsewhere the
            % operator's own Waveforms protocol still supplies it and there
            % is nothing for AO to ask for.
            if isfield(controller.OnePhotonProfile,"orange_modulator") && ...
                    ~isfinite(controller.PlanParameters.orange_recording_voltage_v)
                issues(end+1,1)="Set the Orange recording voltage.";
            end
        end

        function names=stalePlanInputs(controller)
            %STALEPLANINPUTS Which groups of inputs the prepared plan predates.
            %   Empty when there is no prepared plan to compare against:
            %   "there is nothing prepared" and "what is prepared is out of
            %   date" are different answers and planStatus tells them apart.
            names=strings(0,1);
            plan=controller.ActiveRunPlan;
            if isempty(plan) || ~isfield(plan,"execution_inputs"), return; end
            current=controller.executionInputs();
            prepared=plan.execution_inputs;
            for name=reshape(string(fieldnames(current)),1,[])
                if name=="schema_version", continue; end
                if ~isfield(prepared,name) || ...
                        ~isequaln(prepared.(name),current.(name))
                    names(end+1,1)=name; %#ok<AGROW>
                end
            end
        end

        function value=planStatus(controller,stale)
            %PLANSTATUS What the experimenter may do next, in one word.
            %
            %     not_ready        the experiment is not describable yet
            %     update_required  describable, but nothing prepared matches it
            %     ready            a prepared plan matches the current inputs
            %     running          an acquisition is in progress
            %
            %   AUTHORITATIVE. Run and Update plan are gated on this, here,
            %   so a direct endpoint call is refused by the same rule a
            %   button is greyed out by. A frontend renders it; it does not
            %   compute it.
            arguments
                controller
                % A string array of stale input groups, passed in by
                % getState, which needs the same list for planReadiness and
                % would otherwise work it out twice. The numeric [] default
                % is the only numeric value ever seen here and means "not
                % supplied"; an empty STRING array means "nothing is stale".
                stale = []
            end
            if controller.LifecycleState=="RUNNING", value="running"; return; end
            if ~isempty(controller.planBlockingIssues()), value="not_ready"; return; end
            if isempty(controller.ActiveRunPlan) || ...
                    strlength(controller.ActiveRunFolder)==0
                value="update_required"; return
            end
            if isnumeric(stale), stale=controller.stalePlanInputs(); end
            if ~isempty(stale)
                value="update_required"; return
            end
            value="ready";
        end

        function report=planReadiness(controller,status,stale)
            %PLANREADINESS planStatus, and why it is what it is.
            arguments
                controller
                status (1,1) string = ""
                stale = []
            end
            if isnumeric(stale), stale=controller.stalePlanInputs(); end
            if strlength(status)==0, status=controller.planStatus(stale); end
            report=struct("schema_version","1.0.0","status",status, ...
                "can_update_plan",status=="update_required" || status=="ready", ...
                "can_run",status=="ready", ...
                "blocking_issues",controller.planBlockingIssues(), ...
                "stale_inputs",stale, ...
                "prepared",~isempty(controller.ActiveRunPlan) && ...
                    strlength(controller.ActiveRunFolder)>0);
            report.message=plan_status_message(status,report);
        end

        function value=statusText(controller)
            value=reshape(controller.Status,[],1);
        end

        function setStatus(controller,message)
            controller.Status=reshape(splitlines(string(message)),[],1);
            controller.bumpRevision();
        end

        % ---------------------------------------------------------------
        % Reference FOV
        % ---------------------------------------------------------------
        function startNewFov(controller)
            %STARTNEWFOV Begin a clean field of view, keeping the rig as it is.
            %   THE FOV/SESSION BOUNDARY, as one operation. With the MATLAB
            %   planning window an experimenter closed Adaptive Optopatch and
            %   reopened it between fields of view, and the useful property of
            %   that habit was not that it restarted anything - it was that
            %   each new field started from a clean EXPERIMENT-SPECIFIC state.
            %   A React session keeps this controller alive for hours, so that
            %   boundary has to be something an operator can ask for.
            %
            %   WHAT IT MEANS. Everything whose meaning is "this biological
            %   field of view" is forgotten: the reference and its identity,
            %   the canonical somata and their stable ids, every per-cell
            %   decision and calibration, and the prepared plan built from
            %   them. The complete list, and the reasoning for each entry, is
            %   clearFovOwnedState - which is the SAME primitive that loading
            %   a snapshot and restoring a saved FOV go through, so the three
            %   transitions cannot come to disagree about what a field of view
            %   owns.
            %
            %   WHAT IT DOES NOT TOUCH. Everything that belongs to the rig or
            %   to the session: the Luminos app and its devices, every DMD and
            %   camera calibration, the run root, the snapshot and protocol
            %   roots, the plan parameters, and the LOADED PROTOCOL. A
            %   protocol is a reusable experimental definition and says
            %   nothing about any particular cell - what depends on the cells
            %   is its RESOLUTION against them, which lives in the prepared
            %   plan and is discarded. Keeping it is what makes "same protocol,
            %   next field" the one-step operation it should be.
            %
            %   NOTHING ON DISK IS TOUCHED. Saved FOV bundles, archived run
            %   folders, protocol files and calibration artifacts are left
            %   exactly as they are; only the live in-memory association with
            %   them is dropped.
            %
            %   ONE REVISION, and it is the only externally visible change:
            %   the clear cannot fail once assertNotRunning has passed, so
            %   there is no state in which this has half happened.
            controller.assertNotRunning("Starting a new FOV");
            controller.clearFovOwnedState();
            controller.Status=[ ...
                "New FOV. The previous reference, cells, per-cell decisions";
                "and prepared plan were cleared. Rig calibration, the loaded";
                "protocol and everything already saved are unchanged.";
                "In Luminos, click Snap for Camera 1, then load it here."];
            controller.bumpRevision();
        end

        function loadSnapshot(controller,snapshotPath)
            %LOADSNAPSHOT Replace the FOV from a Luminos camera snapshot.
            arguments
                controller
                snapshotPath (1,1) string
            end
            controller.assertNotRunning("Loading a snapshot");
            [image,info]=adaptive_optopatch.read_reference_snapshot(snapshotPath, ...
                "ExpectedCameraName",controller.OnePhotonProfile.camera.name, ...
                "RigName",controller.OnePhotonProfile.rig_name);
            controller.matchSimulatedReferenceCamera(info.metadata.voltage_camera);
            controller.adoptReference(image,info);
            controller.ReferenceSourceKind="snapshot";
            controller.ReferenceSourcePath=snapshotPath;
            controller.setStatus(sprintf(['Loaded snapshot:\n%s\nCamera: %s, ' ...
                '%d × %d pixels, binning %.3g.'],info.snapshot_path, ...
                info.camera_name,info.image_size(2),info.image_size(1), ...
                info.camera_bin));
        end

        function choices=snapshotChoices(controller)
            %SNAPSHOTCHOICES Camera snapshots a frontend may ask to have loaded.
            %   MATLAB discovers them; a frontend chooses a choice_id out of
            %   this list. Read from disk on demand rather than carried in
            %   getState(), which is polled and must stay cheap - and this one
            %   opens an image per candidate to answer `loadable` honestly.
            %
            %   The folder of the currently loaded snapshot is always
            %   included, so the reference in use stays visible and is marked
            %   is_current even when the session's Snaps folder has rolled
            %   over to a new day.
            choices=adaptive_optopatch.list_snapshot_choices( ...
                "Roots",controller.snapshotSearchRoots(), ...
                "ExpectedCameraName",controller.OnePhotonProfile.camera.name);
            currentPath=info_string(controller.ReferenceInfo,"snapshot_path");
            for k=1:numel(choices)
                choices(k).is_current=strlength(currentPath)>0 && ...
                    choices(k).path==currentPath;
            end
            controller.SnapshotChoiceCache=choices;
        end

        function loadSnapshotChoice(controller,choiceId)
            %LOADSNAPSHOTCHOICE Load one snapshot named by snapshotChoices().
            %   The id is resolved against a listing this controller produced,
            %   never treated as a path. An id that is not in the current
            %   listing is rejected rather than guessed at - which is what
            %   happens when a file has been removed, or renamed, since the
            %   frontend last asked.
            %
            %   The load itself is loadSnapshot: one canonical path into the
            %   reference FOV, shared with the MATLAB GUI, so camera identity,
            %   crop origin, binning and the DMD transforms recorded with the
            %   snap are read exactly once and in one place.
            arguments
                controller
                choiceId (1,1) string
            end
            choices=controller.SnapshotChoiceCache;
            if isempty(choices) || ~known_and_present(choices,choiceId)
                % Re-listed when the id is unknown OR when the file behind it
                % has gone since the listing was made. Both are the same thing
                % to an operator - the list is out of date - and a stale cache
                % must not turn into a file-not-found naming a path they
                % never chose.
                choices=controller.snapshotChoices();
            end
            index=find([choices.choice_id]==choiceId,1);
            if isempty(index)
                error("adaptive_optopatch:UnknownSnapshotChoice", ...
                    "No camera snapshot is offered as '%s'. Refresh the " + ...
                    "snapshot list and choose again.",choiceId);
            end
            controller.loadSnapshot(choices(index).path);
        end

        function choices=referenceChoices(controller)
            %REFERENCECHOICES Everything this session can start a FOV from.
            %   One listing, two kinds: camera snapshots and saved Adaptive
            %   Optopatch FOVs (see list_reference_choices). MATLAB
            %   discovers them; a frontend picks a choice_id out of this
            %   list and sends that and nothing else.
            %
            %   Read from disk on demand rather than carried in getState(),
            %   which is polled and must stay cheap - this opens an image
            %   per snapshot and a MAT per bundle to answer `loadable`
            %   honestly.
            choices=adaptive_optopatch.list_reference_choices( ...
                "Roots",controller.snapshotSearchRoots(), ...
                "ExpectedCameraName",controller.OnePhotonProfile.camera.name);
            currentPath=controller.ReferenceSourcePath;
            for k=1:numel(choices)
                choices(k).is_current=strlength(currentPath)>0 && ...
                    choices(k).path==currentPath;
            end
            controller.ReferenceChoiceCache=choices;
        end

        function loadReferenceChoice(controller,choiceId)
            %LOADREFERENCECHOICE Load one entry named by referenceChoices().
            %   The id is resolved against a listing this controller
            %   produced, never treated as a path, exactly as
            %   loadSnapshotChoice does - and for the same reason.
            %
            %   The listing says which of the two canonical paths the entry
            %   takes, and this dispatches to it unchanged:
            %
            %     snapshot -> loadSnapshot, a fresh FOV with no cells
            %     ao_fov   -> loadFov, restoring geometry, stable IDs,
            %                 eligibility, calibration and provenance
            %
            %   Nothing here blends the two. An Adaptive Optopatch FOV is
            %   not read through the snapshot reader and does not pretend to
            %   be a camera snap.
            arguments
                controller
                choiceId (1,1) string
            end
            choices=controller.ReferenceChoiceCache;
            if isempty(choices) || ~known_and_present(choices,choiceId)
                % Re-listed when the id is unknown OR the file behind it has
                % gone since the listing was made. Both mean the same thing
                % to an operator - the list is out of date - and a stale
                % cache must not become a file-not-found naming a path they
                % never chose.
                choices=controller.referenceChoices();
            end
            index=find([choices.choice_id]==choiceId,1);
            if isempty(index)
                error("adaptive_optopatch:UnknownReferenceChoice", ...
                    "No reference is offered as '%s'. Refresh the list " + ...
                    "and choose again.",choiceId);
            end
            choice=choices(index);
            if ~choice.loadable
                % The listing already opened this file and could not read
                % it. Refused here with the reason it recorded, rather than
                % left to fail deeper as a raw MAT-file error: an operator
                % gets MATLAB's own explanation, and a genuine fault stays
                % distinguishable from a file that is simply not loadable.
                error("adaptive_optopatch:UnloadableReferenceChoice", ...
                    "'%s' cannot be loaded: %s Refresh the list if this " + ...
                    "has since changed.",choiceId,choice.issue);
            end
            switch choice.kind
                case "snapshot"
                    controller.loadSnapshot(choice.path);
                case "ao_fov"
                    controller.loadFov(choice.path);
                otherwise
                    error("adaptive_optopatch:UnknownReferenceKind", ...
                        "'%s' is offered as kind '%s', which this " + ...
                        "package does not know how to load.", ...
                        choiceId,choice.kind);
            end
        end

        function [path,fovState]=saveNextFov(controller)
            %SAVENEXTFOV Save the current FOV as the next numbered bundle.
            %   Writes <snapshot>_FOV###.mat beside the camera snapshot this
            %   FOV was drawn on, taking the next unused number. It never
            %   replaces an existing bundle and never touches the snapshot
            %   itself - see next_fov_bundle_path.
            %
            %   The bundle is the existing schema-2 FOV state, written by
            %   the existing save_fov_state, so what comes back through
            %   loadFov is what every other saved FOV carries. There is
            %   deliberately no second persistence format for "the FOV a
            %   browser saved".
            controller.assertNotRunning("Saving a FOV");
            [folder,stem]=controller.fovBundleIdentity();
            path=adaptive_optopatch.next_fov_bundle_path(folder,stem);
            fovState=controller.saveFov(path);
            % The listing now has an entry it did not have, and the newly
            % written bundle is what the session is working from.
            controller.ReferenceSourceKind="ao_fov";
            controller.ReferenceSourcePath=path;
            controller.ReferenceChoiceCache=[];
            controller.setStatus(sprintf( ...
                "Saved FOV %s with %d cells to\n%s", ...
                fovState.fov_id,numel(fovState.cells),path));
        end

        function setReferenceData(controller,image,info,somaPolygons)
            %SETREFERENCEDATA Install a reference image and optional somata.
            arguments
                controller
                image (:,:) {mustBeNumeric}
                info (1,1) struct
                somaPolygons cell = {}
            end
            controller.assertNotRunning("Replacing the reference image");
            controller.adoptReference(image,info);
            controller.setSomaPolygons(somaPolygons);
        end

        function fovState=loadFov(controller,path)
            %LOADFOV Restore a saved Adaptive Optopatch FOV from its bundle.
            %   The canonical path for kind="ao_fov" in the unified chooser,
            %   and the one the MATLAB planning window's file dialog uses.
            %   Everything about what a bundle contains, and what restoring
            %   it means, is setFovState's; this adds only the file.
            arguments
                controller
                path (1,1) string
            end
            fovState=adaptive_optopatch.load_fov_state(path);
            controller.setFovState(fovState);
            controller.ReferenceSourceKind="ao_fov";
            controller.ReferenceSourcePath=path;
        end

        function setFovState(controller,fovState)
            %SETFOVSTATE Adopt a persistent FOV as the canonical session FOV.
            arguments
                controller
                fovState (1,1) struct
            end
            controller.assertNotRunning("Loading a saved FOV");
            reference=fovState.reference;
            if controller.OnePhotonProfile.rig_name=="Spinning_Upright" && ...
                    (string(reference.rig_name)~="Spinning_Upright" || ...
                    string(reference.voltage_camera.name)~= ...
                    controller.OnePhotonProfile.camera.name)
                error("adaptive_optopatch:WrongReferenceCamera", ...
                    "Load a Spinning_Upright FOV from Orca Flash Orange.");
            end
            controller.matchSimulatedReferenceCamera(reference.voltage_camera);
            % The FOV being replaced is forgotten first, through the same
            % primitive an explicit New FOV uses; what a saved bundle adds
            % is that it then puts its OWN cells and decisions in place of
            % the cleared ones. See clearFovOwnedState.
            controller.clearFovOwnedState();
            controller.ReferenceImage=single(reference.reference_image);
            controller.ReferenceInfo=reference_info_from_model(reference);
            % A saved FOV, whether or not it arrived from a file: loadFov
            % adds the path afterwards. Never "snapshot" - the cells and
            % decisions restored here are exactly what a snapshot has none of.
            controller.ReferenceSourceKind="ao_fov";
            polygons=fovState.canonical_roi_polygons;
            if isempty(polygons)
                polygons=masks_to_polygons(fovState.canonical_roi_masks);
            end
            controller.FovGeometry=adaptive_optopatch.create_fov_geometry( ...
                double(reference.image_size(1:2)));
            controller.FovGeometry.polygons=reshape(polygons,[],1);
            controller.FovGeometry.cell_ids=string({fovState.cells.cell_id})';
            controller.FovGeometry.next_cell_index= ...
                double(fovState.next_cell_index);
            controller.CellState=fovState;
            if isfield(reference,"source_roi_transfer")
                controller.RoiTransfer=reference.source_roi_transfer;
            end
            controller.applyFovPlanParameters(fovState,reference);
            controller.setStatus(sprintf( ...
                "Loaded persistent FOV %s with %d stable cells.", ...
                fovState.fov_id,numel(fovState.cells)));
        end

        function fovState=saveFov(controller,path)
            fovState=controller.currentFovState();
            adaptive_optopatch.save_fov_state(path,fovState);
            controller.CellState=fovState;
            controller.bumpRevision();
        end

        function display=referenceDisplayImage(controller)
            %REFERENCEDISPLAYIMAGE Eight-bit view of the reference FOV.
            %   Deliberately not part of getState(): a state snapshot is read
            %   about once a second by every open frontend, and an image on
            %   that poll would put a camera frame on the wire each time. A
            %   view fetches this separately, and only when
            %   fov.reference_revision says the reference has changed.
            %
            %   Same size as the reference image, so a pixel here is the same
            %   pixel there and snapshot-intrinsic coordinates carry over
            %   unchanged. Empty before a reference is loaded.
            %
            %   READ ONLY: it derives a picture from state that already
            %   exists and bumps no revision.
            display=adaptive_optopatch.reference_display_image( ...
                controller.ReferenceImage);
        end

        function display=referenceDisplayImageFor(controller,expectedReferenceRevision)
            %REFERENCEDISPLAYIMAGEFOR The picture, only if it is still that one.
            %   The identity-checked form of referenceDisplayImage, and the
            %   one a frontend fetching pixels over a wire must use.
            %
            %   WHAT THIS PREVENTS. A view reads the state, sees reference
            %   A, and asks for pixels. Between the two, the reference is
            %   replaced - by this browser, by another one, or in the MATLAB
            %   planning window - and the pixels that come back are B's. The
            %   view has no way to tell: it never asked for anything
            %   identifiable, so it labels whatever arrived "A", and if A and
            %   B are the same size nothing downstream can notice. A polygon
            %   drawn on those pixels is then drawn on the wrong cells.
            %
            %   So the caller names the reference it believes is loaded and
            %   the controller - which owns that identity - decides. A
            %   mismatch returns EMPTY rather than the current image: the
            %   view asked a question about A and there is no honest answer
            %   in B's pixels. It refetches when the next state poll reports
            %   the new fov.reference_revision.
            %
            %   THE IDENTITY IS fov.reference_revision, which is bumped by
            %   advanceReferenceIdentity and by nothing else - see there for
            %   why that is the whole of what makes one reference a different
            %   reference from another.
            %
            %   READ ONLY, exactly like referenceDisplayImage.
            arguments
                controller
                expectedReferenceRevision (1,1) double
            end
            if expectedReferenceRevision~=controller.ReferenceRevision
                display=uint8([]);
                return
            end
            display=controller.referenceDisplayImage();
        end

        function setSomaPolygons(controller,polygons,options)
            %SETSOMAPOLYGONS Replace all canonical somata at once.
            %   Saved cell IDs are kept when their count matches, so a
            %   restored FOV or planning bundle does not renumber cells.
            arguments
                controller
                polygons cell
                options.CellIds string = strings(0,1)
            end
            controller.assertNotRunning("Replacing soma polygons");
            polygons=reshape(polygons,[],1);
            keep=true(numel(polygons),1);
            for k=1:numel(polygons)
                keep(k)=~isempty(polygons{k}) && size(polygons{k},2)==2;
            end
            polygons=polygons(keep);
            cellIds=reshape(options.CellIds,[],1);
            if numel(cellIds)~=numel(polygons)
                cellIds=compose("cell_%03d",(1:numel(polygons))');
            end
            geometry=adaptive_optopatch.create_fov_geometry( ...
                controller.referenceImageSize());
            geometry.polygons=polygons;
            geometry.cell_ids=cellIds;
            geometry.next_cell_index=next_index_after(cellIds);
            controller.FovGeometry=geometry;
            controller.invalidateCellSummary();
            controller.markEditableChanged();
            controller.bumpRevision();
        end

        function clearSomata(controller)
            controller.setSomaPolygons({});
        end

        function report=transferRoisFromPackage(controller,packageOrPath,options)
            %TRANSFERROISFROMPACKAGE Put an archived FOV's somata on today's snap.
            %   The manual-revisit path: load today's Orca Flash Orange snap
            %   first (loadSnapshot / the chooser), then call this with the
            %   reference package (export_fov_reference_package) and the
            %   global correction the operator chose. Today's snap stays the
            %   reference; the archived run is not touched.
            %
            %   Geometry is mapped explicitly (map_reference_grid): crop
            %   origin differences are exact pixel offsets, anything else
            %   incompatible is refused. Shift/rotation are applied to the
            %   ORIGINAL polygons (transform_roi_polygons, conventions
            %   there). Stable cell IDs and Record flags are kept; Blue
            %   stimulation is enabled only for StimulationCellIds (default:
            %   none - choose targets in the editor). Off-frame cells and
            %   ExcludeCellIds are left out and listed in the ID map.
            %   Individual somata are then edited with the normal editor.
            arguments
                controller
                packageOrPath
                options.ShiftXy (1,2) double = [0 0]
                options.RotationDeg (1,1) double = 0
                options.Center (1,2) double = [NaN NaN]
                options.ExcludeCellIds string = strings(0,1)
                options.StimulationCellIds string = strings(0,1)
                options.UsePackageMaskSettings (1,1) logical = true
                options.ReplaceExistingCells (1,1) logical = false
            end
            controller.assertNotRunning("Transferring ROIs");
            if isempty(controller.ReferenceImage) || isempty(controller.ReferenceInfo)
                error("adaptive_optopatch:NoCurrentSnapshot", ...
                    "Load today's Orca Flash Orange snap first, then transfer the ROIs onto it.");
            end
            if ~options.ReplaceExistingCells && ~isempty(controller.FovGeometry.polygons)
                error("adaptive_optopatch:CellsAlreadyPresent", ...
                    "This reference already has %d somata. Load a fresh snap, or pass ReplaceExistingCells=true.", ...
                    numel(controller.FovGeometry.polygons));
            end
            package=packageOrPath;
            if ~isstruct(package)
                package=adaptive_optopatch.read_fov_reference_package(string(packageOrPath));
            end
            grid=adaptive_optopatch.map_reference_grid(package,controller.ReferenceInfo);
            if ~grid.compatible
                error("adaptive_optopatch:IncompatibleReferenceGeometry", ...
                    "The archived ROIs cannot be mapped onto this snap: %s", ...
                    strjoin(grid.issues,"; "));
            end
            imageSize=controller.referenceImageSize();
            [polygons,status,T]=adaptive_optopatch.transform_roi_polygons( ...
                package.camera_space.soma_polygons,imageSize, ...
                "GridOffsetXy",grid.offset_xy,"ShiftXy",options.ShiftXy, ...
                "RotationDeg",options.RotationDeg,"Center",options.Center);
            ids=package.cell_ids;
            unknown=setdiff([options.ExcludeCellIds(:);options.StimulationCellIds(:)],ids);
            if ~isempty(unknown)
                error("adaptive_optopatch:UnknownCellId","Not in the package: %s",strjoin(unknown,", "));
            end
            excluded=ismember(ids,options.ExcludeCellIds);
            keep=~excluded & ~status.off_frame;
            state=repmat("transferred",numel(ids),1);
            state(status.clipped)="transferred_clipped";
            state(status.off_frame)="off_frame";
            state(excluded)="excluded_by_operator";
            current=ids; current(~keep)="";
            idMap=struct("source_cell_id",num2cell(ids),"current_cell_id",num2cell(current), ...
                "state",num2cell(state),"inside_fraction",num2cell(status.inside_fraction), ...
                "edited",false);
            controller.CellState=struct([]);
            controller.setSomaPolygons(polygons(keep),"CellIds",ids(keep));
            keptIds=ids(keep);
            if ~isempty(keptIds)
                rec=package.cells.recording_enabled(keep);
                edits=struct("cell_id",num2cell(keptIds),"RecordingEnabled",num2cell(logical(rec)), ...
                    "StimulationEnabled",num2cell(ismember(keptIds,options.StimulationCellIds)));
                controller.setCellEligibilityBatch(edits);
            end
            if options.UsePackageMaskSettings
                controller.setPlanParameters(struct( ...
                    "orange_expansion_pixels",package.settings.orange_expansion_pixels, ...
                    "blue_mask_adjustment_pixels",package.settings.blue_mask_adjustment_pixels));
            end
            pairs=package.candidate_pairs;
            controller.RoiTransfer=struct( ...
                "schema_version","1.0.0", ...
                "package_folder",string(package.package_folder), ...
                "package_fov_id",package.fov_id, ...
                "package_source_acquisition",string(package.provenance.acquisition_directory), ...
                "current_snapshot",string(controller.ReferenceInfo.snapshot_path), ...
                "grid",grid, ...
                "shift_xy",options.ShiftXy,"rotation_deg",options.RotationDeg, ...
                "rotation_center_xy",options.Center, ...
                "conventions","see adaptive_optopatch.transform_roi_polygons", ...
                "source_to_current_matrix",T, ...
                "id_map",idMap, ...
                "cell_edits",struct("cell_id",{},"kind",{},"at",{}), ...
                "candidate_pairs",adaptive_optopatch.resolve_transferred_pairs(pairs,idMap), ...
                "mask_settings",struct("orange_expansion_pixels",package.settings.orange_expansion_pixels, ...
                    "blue_mask_adjustment_pixels",package.settings.blue_mask_adjustment_pixels, ...
                    "applied",options.UsePackageMaskSettings), ...
                "transferred_at",string(datetime("now"),"yyyy-MM-dd'T'HH:mm:ss"));
            report=controller.RoiTransfer;
            nClip=nnz(status.clipped & keep); nOff=nnz(status.off_frame);
            controller.setStatus(sprintf(['Transferred %d of %d somata from %s ' ...
                '(shift %+.1f, %+.1f px; rotation %+.2f deg). %d clipped, %d off-frame, ' ...
                '%d excluded. Edit individual somata, then save the FOV.'], ...
                nnz(keep),numel(ids),package.fov_id,options.ShiftXy,options.RotationDeg, ...
                nClip,nOff,nnz(excluded)));
            controller.bumpRevision();
        end

        function report=importSegmentation(controller)
            %IMPORTSEGMENTATION Replace the somata with the loaded snapshot's saved segmentation.
            %   The Luminos Cell Segmentation tab saves <stem>_segmentation.mat
            %   beside a snap: soma masks in that snap's pixels. This makes
            %   them AO's canonical somata - one exact pixel-edge polygon per
            %   cell (label_image_to_polygons), cell_id cell_<label> - and
            %   nothing more: targets, spirals and DMD masks are derived from
            %   them by AO exactly as for drawn somata.
            %
            %   REPLACES, IT DOES NOT MERGE. Every current soma and every
            %   per-cell decision and Blue calibration is discarded first:
            %   those are keyed by cell_id, and an imported cell_007 is not
            %   the cell an earlier cell_007 was. The prepared plan becomes
            %   stale exactly as after any soma edit. Reloading after the
            %   segmentation was edited is the same operation again.
            %
            %   Refused unless the reference is a camera snapshot (not a
            %   restored AO FOV) whose segmentation matches its pixels
            %   (read_cell_segmentation).
            controller.assertNotRunning("Loading a segmentation");
            sidecar=controller.segmentationSidecarPath();
            if strlength(sidecar)==0
                error("adaptive_optopatch:NoSegmentation", ...
                    "Load a camera snapshot first; a segmentation belongs to a snapshot.");
            end
            snapImage=controller.snapshotPixelsAsSaved();
            segmentation=adaptive_optopatch.read_cell_segmentation(sidecar,snapImage);
            [polygons,labels,report]=adaptive_optopatch.label_image_to_polygons( ...
                segmentation.label_image);
            cellIds=compose("cell_%03d",labels);
            controller.CellState=struct([]);
            controller.setSomaPolygons(polygons,"CellIds",cellIds);
            info=dir(sidecar);
            controller.SegmentationSource=struct( ...
                "path",sidecar, ...
                "schema_version",string(segmentation.schema_version), ...
                "snap_image_sha256",string(segmentation.snap.image_sha256), ...
                "modified_at",string(segmentation.metadata.modified_at), ...
                "file_modified",string(datetime(info.datenum,"ConvertFrom","datenum"), ...
                    "yyyy-MM-dd'T'HH:mm:ss"), ...
                "methods",reshape(string(segmentation.metadata.methods),1,[]), ...
                "label_image",segmentation.label_image, ...
                "cell_labels",reshape(labels,1,[]), ...
                "dropped_pieces",report.dropped, ...
                "imported_at",string(datetime("now"),"yyyy-MM-dd'T'HH:mm:ss"), ...
                "edited_in_ao",false);
            message=sprintf("Loaded %d cells from %s.",numel(polygons),sidecar);
            if ~isempty(report.dropped)
                message=message+sprintf(" Cells %s were in several pieces; their largest piece is used.", ...
                    strjoin(string([report.dropped.label]),", "));
            end
            controller.setStatus(message);
            controller.bumpRevision();
        end

        function path=segmentationSidecarPath(controller)
            %SEGMENTATIONSIDECARPATH <stem>_segmentation.mat of the loaded snapshot, or "".
            path="";
            if controller.ReferenceSourceKind~="snapshot", return; end
            snapshot=info_string(controller.ReferenceInfo,"snapshot_path");
            if strlength(snapshot)==0, return; end
            [folder,stem]=fileparts(snapshot);
            path=string(fullfile(folder,stem+"_segmentation.mat"));
        end

        % ---------------------------------------------------------------
        % Canonical soma geometry and per-cell decisions
        % ---------------------------------------------------------------
        function cellId=addSomaPolygon(controller,verticesXy)
            %ADDSOMAPOLYGON Commit one drawn soma into canonical state.
            arguments
                controller
                verticesXy (:,2) double
            end
            controller.assertNotRunning("Adding a soma");
            if isempty(controller.ReferenceImage)
                error("adaptive_optopatch:InvalidCanonicalRoi", ...
                    "Load a reference image before adding a soma polygon.");
            end
            [controller.FovGeometry,cellId]=adaptive_optopatch.add_soma_polygon( ...
                controller.FovGeometry,verticesXy);
            controller.noteSomaEditedAfterImport();
            controller.noteRoiTransferEdit(cellId,"added");
            controller.invalidateCellSummary();
            controller.markEditableChanged();
            controller.bumpRevision();
        end

        function updateSomaPolygon(controller,cellId,verticesXy)
            %UPDATESOMAPOLYGON Move one soma without changing its identity.
            arguments
                controller
                cellId (1,1) string
                verticesXy (:,2) double
            end
            controller.assertNotRunning("Editing a soma");
            controller.FovGeometry=adaptive_optopatch.update_soma_polygon( ...
                controller.FovGeometry,cellId,verticesXy);
            controller.noteSomaEditedAfterImport();
            controller.noteRoiTransferEdit(cellId,"edited");
            controller.invalidateCellSummary();
            controller.markEditableChanged();
            controller.bumpRevision();
        end

        function deleteCell(controller,cellId)
            arguments
                controller
                cellId (1,1) string
            end
            controller.assertNotRunning("Deleting a soma");
            controller.FovGeometry=adaptive_optopatch.delete_soma_polygon( ...
                controller.FovGeometry,cellId);
            controller.noteSomaEditedAfterImport();
            controller.noteRoiTransferEdit(cellId,"deleted");
            controller.invalidateCellSummary();
            controller.markEditableChanged();
            controller.bumpRevision();
        end

        function fovState=setCellEligibility(controller,cellId,options)
            arguments
                controller
                cellId (1,1) string
                options.RecordingEnabled = []
                options.StimulationEnabled = []
            end
            if isempty(options.RecordingEnabled) && isempty(options.StimulationEnabled)
                error("adaptive_optopatch:CellEligibilityRequired", ...
                    "Specify RecordingEnabled or StimulationEnabled.");
            end
            controller.assertNotRunning("Changing cell eligibility");
            % cellDecisionState, not currentFovState: a checkbox must not
            % rasterise somata or archive the rig. See cellDecisionState.
            fovState=adaptive_optopatch.update_cell_eligibility( ...
                controller.cellDecisionState(),cellId, ...
                "RecordingEnabled",options.RecordingEnabled, ...
                "StimulationEnabled",options.StimulationEnabled);
            controller.CellState=fovState;
            % The cell summary is NOT invalidated. It caches
            % summarize_soma_geometry, which is a pure function of
            % FovGeometry - area, centroid, edge distance and the
            % cross-cell overlap that decides QC. An eligibility decision
            % touches CellState and no polygon, so throwing the cache away
            % here only forced every soma to be rasterised again, over the
            % whole reference image, on the very next read of the cell
            % table. That is the expensive work a checkbox used to drag
            % behind it.
            %
            % A PROJECTED RECORDING MASK IS, though. Record eligibility is
            % exactly which cells the Orange mask contains, so a preview
            % that survived this would be showing the operator one set of
            % cells while they chose an illumination level for another.
            % Cleared here rather than through markEditableChanged, which
            % this deliberately does not call.
            controller.clearRecordingMask();
            controller.bumpRevision();
        end

        function fovState=setCellEligibilityBatch(controller,edits)
            %SETCELLELIGIBILITYBATCH Apply many cells' decisions as one change.
            %   ONE REVISION FOR THE WHOLE BATCH, which is what a committed
            %   target selection needs: applying a dozen decisions one
            %   action at a time would bump the revision a dozen times and
            %   make each one's expected_revision stale for the next.
            %
            %   NO ENDPOINT REACHES THIS. It is applyPlanDraft's, and a
            %   frontend commits a selection by sending a whole draft -
            %   there is deliberately not a second way to commit one.
            %
            %   ALL OR NOTHING. Every edit is validated against the current
            %   cell record before any of them is kept, so a batch naming a
            %   cell that does not exist changes nothing at all rather than
            %   leaving the selection half applied - which is the one state
            %   an operator could not see and could not undo.
            %
            %   Each entry is a struct with a cell_id and whichever of
            %   RecordingEnabled, StimulationEnabled and SelectedBlueVoltageV
            %   it means to change; an omitted field leaves that decision
            %   alone, exactly as the single-cell forms do.
            %
            %   THE BLUE VOLTAGE TRAVELS WITH THE TWO FLAGS because the
            %   controller already treats the three as one group: all three
            %   are in executionInputs.cell_decisions, and a stale plan
            %   reports them under one label. They were committed differently
            %   only on the frontend, where the voltage went straight to the
            %   backend per edit while the flags waited for Update plan.
            %
            %   It is stored the way setCellBlueVoltage stores it - through
            %   update_cell_calibration, carrying the existing notes and
            %   acquisition forward and NOT replacing the calibration
            %   snapshot - so committing a draft records a value without
            %   claiming it was measured.
            arguments
                controller
                edits struct
            end
            controller.assertNotRunning("Changing cell eligibility");
            fovState=controller.cellDecisionState();
            known=strings(1,0);
            if ~isempty(fovState.cells)
                known=string({fovState.cells.cell_id});
            end

            % VALIDATED IN FULL BEFORE ANYTHING IS APPLIED. An out-of-range
            % voltage in the last entry must not leave the first three
            % committed - applyPlanDraft would roll the commit back, but the
            % cheaper and clearer guarantee is not to start.
            for k=1:numel(edits)
                edit=edits(k);
                if ~isfield(edit,"cell_id")
                    error("adaptive_optopatch:CellEligibilityRequired", ...
                        "Every eligibility edit needs a cell_id.");
                end
                cellId=string(edit.cell_id);
                if ~any(known==cellId)
                    error("adaptive_optopatch:UnknownCellId", ...
                        "Unknown cell ID: %s",cellId);
                end
                recording=batch_flag(edit,"RecordingEnabled");
                stimulation=batch_flag(edit,"StimulationEnabled");
                voltage=batch_value(edit,"SelectedBlueVoltageV");
                if isempty(recording) && isempty(stimulation) && isempty(voltage)
                    error("adaptive_optopatch:CellEligibilityRequired", ...
                        "Specify RecordingEnabled, StimulationEnabled or " + ...
                        "SelectedBlueVoltageV for '%s'.",cellId);
                end
                if ~isempty(voltage)
                    % Throws on anything outside (0,5]; the same authority
                    % the single-cell action uses.
                    validate_blue_voltage(voltage);
                end
            end

            for k=1:numel(edits)
                edit=edits(k);
                cellId=string(edit.cell_id);
                recording=batch_flag(edit,"RecordingEnabled");
                stimulation=batch_flag(edit,"StimulationEnabled");
                voltage=batch_value(edit,"SelectedBlueVoltageV");
                if ~isempty(recording) || ~isempty(stimulation)
                    fovState=adaptive_optopatch.update_cell_eligibility( ...
                        fovState,cellId, ...
                        "RecordingEnabled",recording, ...
                        "StimulationEnabled",stimulation);
                end
                if ~isempty(voltage)
                    fovState=apply_blue_voltage(fovState,cellId, ...
                        validate_blue_voltage(voltage));
                end
            end
            controller.CellState=fovState;
            % Decisions only: see setCellEligibility for why the geometry
            % cache is left alone, and why a projected recording mask is
            % not - a batch can change which cells are recorded just as a
            % single checkbox can.
            controller.clearRecordingMask();
            controller.bumpRevision();
        end

        function setCellCalibration(controller,cellId,commandVoltageV,notes)
            arguments
                controller
                cellId (1,1) string
                commandVoltageV (1,1) double = NaN
                notes (1,1) string = ""
            end
            controller.assertNotRunning("Changing a cell calibration");
            % Deliberately the FULL state, unlike setCellBlueVoltage. This
            % writes a calibration SNAPSHOT - the rasterised mask, the pulse
            % duration and the OBIS power the value was measured at - so the
            % spatial artifacts are what it is recording, not overhead. It is
            % also not an interactive edit: no action endpoint reaches it, and
            % it runs once at the end of a Blue ramp review.
            fovState=controller.currentFovState();
            ids=string({fovState.cells.cell_id}); index=find(ids==cellId,1);
            replaceSnapshot=true;
            if isfield(fovState.cells,"blue_calibration")
                replaceSnapshot=isempty(fovState.cells(index).blue_calibration);
            end
            fovState=adaptive_optopatch.update_cell_calibration(fovState,cellId, ...
                "CommandVoltageV",commandVoltageV,"Notes",notes, ...
                "PulseDurationMs",controller.currentPulseDurationMs(), ...
                "ObisPowerW",controller.currentObisPowerW(), ...
                "ReplaceCalibrationSnapshot",replaceSnapshot);
            controller.CellState=fovState;
            % A calibration is a decision about a cell, not its geometry:
            % see setCellEligibility.
            controller.bumpRevision();
        end

        function setCellBlueVoltage(controller,cellId,voltage)
            %SETCELLBLUEVOLTAGE Edit the per-cell 488 nm calibration value.
            %   This is a stored calibration, not a GUI command source: the
            %   resolver still owns 1P voltage precedence.
            arguments
                controller
                cellId (1,1) string
                voltage
            end
            controller.assertNotRunning("Changing a cell calibration");
            voltage=validate_blue_voltage(voltage);
            % A stored voltage is a decision about a cell, so it takes the
            % decision path. ReplaceCalibrationSnapshot is false below, which
            % is what makes that safe: a snapshot would need the rasterised
            % mask this state deliberately does not carry.
            fovState=controller.cellDecisionState();
            ids=string({fovState.cells.cell_id});
            if ~any(ids==cellId)
                error("adaptive_optopatch:UnknownCellId", ...
                    "Unknown cell ID: %s",cellId);
            end
            % Shared with the draft commit, so the two ways of storing a
            % voltage cannot disagree about its provenance.
            fovState=apply_blue_voltage(fovState,cellId,voltage);
            controller.CellState=fovState;
            % A calibration is a decision about a cell, not its geometry:
            % see setCellEligibility.
            controller.bumpRevision();
        end

        function applyCellState(controller,fovState)
            %APPLYCELLSTATE Adopt per-cell decisions produced elsewhere.
            %   The Blue-ramp review returns a whole FOV state; its cell
            %   records become canonical without disturbing geometry.
            arguments
                controller
                fovState (1,1) struct
            end
            controller.assertNotRunning("Applying a calibration decision");
            controller.CellState=fovState;
            % A calibration is a decision about a cell, not its geometry:
            % see setCellEligibility.
            controller.bumpRevision();
        end

        function summary=cellSummary(controller)
            %CELLSUMMARY Canonical per-cell geometry, QC, and decisions.
            if isempty(controller.CellSummaryCache)
                controller.CellSummaryCache= ...
                    adaptive_optopatch.summarize_soma_geometry( ...
                    controller.FovGeometry);
                controller.CellSummaryComputations= ...
                    controller.CellSummaryComputations+1;
            end
            summary=controller.CellSummaryCache;
        end

        function masks=somaMasks(controller)
            masks=adaptive_optopatch.soma_polygon_masks(controller.FovGeometry);
        end

        % ---------------------------------------------------------------
        % Editable plan parameters
        % ---------------------------------------------------------------
        function report=showRecordingMask(controller)
            %SHOWRECORDINGMASK Project the Orange recording mask for inspection.
            %   The same mask, the same Orange-DMD calibration and the same
            %   remapping an acquisition uses - prepare_luminos_orange_mask
            %   with the live target bundle - so what the operator looks at
            %   through the live camera IS what will be recorded through.
            %   A preview drawn any other way would be a drawing of the
            %   recording rather than the recording's own geometry.
            %
            %   IT APPLIES NO POWER. mod594 is not touched, the 594 shutter
            %   is not touched, and the Orange recording voltage is not
            %   read. Brightness while previewing stays entirely with the
            %   ordinary Luminos orange control, which is the point: the
            %   operator tunes that against the live camera and then types
            %   what they chose into AO, which applies it only while
            %   acquiring. A preview that applied AO's own level would be
            %   showing them the answer instead of letting them find it.
            controller.assertNotRunning("Showing the recording mask");
            if isempty(controller.ReferenceImage)
                error("adaptive_optopatch:NoReferenceForRecordingMask", ...
                    "Load a reference FOV before showing the recording mask.");
            end
            if isempty(controller.FovGeometry.polygons)
                error("adaptive_optopatch:NoTargetsForRecordingMask", ...
                    "Draw at least one soma before showing the recording mask.");
            end
            % Replaces whatever is up, rather than stacking a second claim.
            controller.clearRecordingMask();
            [~,targets]=controller.buildSpatialArtifacts();
            ownership=adaptive_optopatch.claim_dmd_pattern_ownership( ...
                controller.orangeDmdDevice());
            try
                configuration=adaptive_optopatch.prepare_luminos_orange_mask( ...
                    controller.LuminosApp,targets,"DryRun",false, ...
                    "Profile",controller.OnePhotonProfile);
            catch exception
                % An error must not leave the device claimed and showing
                % half a pattern. Released first, then blanked, then the
                % original exception is raised: cleanup never replaces the
                % message that says what went wrong.
                controller.releaseRecordingMaskDevice(ownership);
                rethrow(exception)
            end
            controller.RecordingMaskPreview=struct( ...
                "schema_version","1.0.0", ...
                "shown_at",string(datetime("now","TimeZone","local")), ...
                "dmd_name",configuration.dmd_name, ...
                "recording_cell_ids",configuration.recording_cell_ids, ...
                "recording_cell_count",configuration.recording_cell_count, ...
                "orange_expansion_pixels",configuration.orange_expansion_pixels, ...
                "calibration_identity",configuration.calibration_identity, ...
                "owned_pattern_fingerprint",configuration.owned_pattern_fingerprint, ...
                "ownership",ownership);
            report=controller.RecordingMaskPreview;
            controller.setStatus(sprintf( ...
                "Recording mask shown on %s for %d cell(s). Tune the orange " + ...
                "level with the ordinary Luminos control, then enter it as " + ...
                "the Orange recording voltage.", ...
                configuration.dmd_name,configuration.recording_cell_count));
            controller.bumpRevision();
        end

        function clearRecordingMask(controller)
            %CLEARRECORDINGMASK Blank DMD_Orange and release AO's claim on it.
            %   Safe to call when nothing is projected, which is what lets
            %   every path that invalidates a preview call it unconditionally.
            if isempty(controller.RecordingMaskPreview), return; end
            preview=controller.RecordingMaskPreview;
            controller.RecordingMaskPreview=struct([]);
            controller.releaseRecordingMaskDevice(preview.ownership);
        end

        function setPlanParameter(controller,name,value)
            %SETPLANPARAMETER Update one canonical editable plan value.
            name=plan_parameter_name(name);
            controller.assertNotRunning("Changing plan parameters");
            controller.PlanParameters.(name)=coerce_plan_value(name,value);
            controller.markEditableChanged("InvalidatesRecordingMask", ...
                name~="orange_recording_voltage_v");
            controller.bumpRevision();
        end

        function setPlanParameters(controller,parameters)
            %SETPLANPARAMETERS Apply every recognized field of a parameter struct.
            arguments
                controller
                parameters (1,1) struct
            end
            controller.assertNotRunning("Changing plan parameters");
            names=string(fieldnames(parameters))';
            for name=names
                if name=="dmd_erosion_pixels" && ...
                        ~isfield(parameters,"blue_mask_adjustment_pixels")
                    % Legacy bundles stored an erosion magnitude; the
                    % canonical parameter is a signed adjustment.
                    controller.PlanParameters.blue_mask_adjustment_pixels= ...
                        -double(parameters.dmd_erosion_pixels);
                    continue
                end
                if ~isfield(controller.PlanParameters,name), continue; end
                controller.PlanParameters.(name)= ...
                    coerce_plan_value(name,parameters.(name));
            end
            controller.markEditableChanged();
            controller.bumpRevision();
        end

        % ---------------------------------------------------------------
        % Pulse protocol
        % ---------------------------------------------------------------
        function protocol=loadProtocol(controller,path)
            protocol=adaptive_optopatch.load_protocol(path);
            controller.setProtocol(protocol,path);
        end

        function setProtocol(controller,protocol,path)
            arguments
                controller
                protocol (1,1) struct
                path (1,1) string = ""
            end
            controller.assertNotRunning("Loading a protocol");
            report=adaptive_optopatch.validate_protocol(protocol);
            if ~report.passed
                error("adaptive_optopatch:InvalidProtocol", ...
                    "%s",strjoin(report.issues,newline));
            end
            controller.Protocol=report.protocol;
            controller.ProtocolPath=path;
            controller.ProtocolSummary= ...
                adaptive_optopatch.summarize_protocol(report.protocol);
            controller.markEditableChanged();
            controller.bumpRevision();
        end

        function choices=protocolChoices(controller)
            %PROTOCOLCHOICES Protocols a frontend may ask to have loaded.
            %   MATLAB discovers them; a frontend chooses a choice_id out of
            %   this list. Read from disk on demand rather than carried in
            %   getState(), which is polled and must stay cheap.
            %
            %   The folder of an already loaded protocol is always included,
            %   so a protocol loaded from somewhere else stays selectable and
            %   is marked is_current.
            choices=adaptive_optopatch.list_protocol_choices( ...
                "Roots",controller.protocolSearchRoots());
            for k=1:numel(choices)
                choices(k).is_current=strlength(controller.ProtocolPath)>0 && ...
                    choices(k).path==controller.ProtocolPath;
            end
            controller.ProtocolChoiceCache=choices;
        end

        function protocol=loadProtocolChoice(controller,choiceId)
            %LOADPROTOCOLCHOICE Load one protocol named by protocolChoices().
            %   The id is resolved against a listing this controller produced,
            %   never treated as a path. An id that is not in the current
            %   listing is rejected rather than guessed at - which is what
            %   happens when a file has been removed since the frontend last
            %   asked.
            arguments
                controller
                choiceId (1,1) string
            end
            choices=controller.ProtocolChoiceCache;
            if isempty(choices) || ~any([choices.choice_id]==choiceId)
                choices=controller.protocolChoices();
            end
            index=find([choices.choice_id]==choiceId,1);
            if isempty(index)
                error("adaptive_optopatch:UnknownProtocolChoice", ...
                    "No pulse protocol is offered as '%s'. Refresh the " + ...
                    "protocol list and choose again.",choiceId);
            end
            protocol=controller.loadProtocol(choices(index).path);
        end

        function forgetMissingProtocol(controller,path)
            %FORGETMISSINGPROTOCOL Record a protocol path that no longer exists.
            arguments
                controller
                path (1,1) string
            end
            controller.Protocol=struct([]);
            controller.ProtocolPath=path;
            controller.ProtocolSummary=struct([]);
            controller.setStatus("Protocol file not found — select a pulse protocol."+ ...
                newline+path);
        end

        % ---------------------------------------------------------------
        % Planning artifacts
        % ---------------------------------------------------------------
        function [reference,targets]=buildSpatialArtifacts(controller,options)
            %BUILDSPATIALARTIFACTS Reference model and target bundle for the current FOV.
            arguments
                controller
                options.PulseDurationMs (1,1) double {mustBePositive} = 5
                % Spatial plan parameters to use INSTEAD of the committed
                % ones, for a read-only caller. Empty means the committed
                % ones, which is what every writing caller passes.
                %
                % It exists so that a preview can draw the numbers the
                % operator can currently see in the spatial controls, which
                % may be an uncommitted draft. Showing a draft value in the
                % box while drawing the committed geometry beside it and
                % calling it "current" is the one thing that surface must
                % not do. NOTHING IS COMMITTED: the override is applied to a
                % local copy and the controller's PlanParameters are not
                % touched.
                options.Parameters struct = struct([])
            end
            geometry=controller.FovGeometry;
            if isempty(controller.ReferenceImage) || isempty(geometry.polygons)
                error("adaptive_optopatch:NothingToSave", ...
                    "Load an image and draw at least one soma ROI.");
            end
            parameters=controller.PlanParameters;
            if ~isempty(options.Parameters)
                for name=reshape(string(fieldnames(options.Parameters)),1,[])
                    parameters.(name)=options.Parameters.(name);
                end
            end
            masks=controller.somaMasks();
            fovId=string(matlab.lang.makeValidName( ...
                char(controller.ReferenceInfo.snapshot_name)));
            reference=adaptive_optopatch.create_reference_model( ...
                controller.ReferenceImage,masks,controller.ReferenceInfo.metadata, ...
                "MicronsPerPixel",parameters.microns_per_pixel, ...
                "FovId",fovId, ...
                "SourceExperiment",controller.ReferenceInfo.snapshot_directory, ...
                "CellIds",geometry.cell_ids,"RoiPolygons",geometry.polygons);
            if ~isempty(controller.CellState)
                reference=merge_reference_cell_state(reference,controller.CellState);
            end
            reference.source_snapshot=controller.ReferenceInfo.snapshot_path;
            % The exact masks the somata were imported from (or empty), so
            % the archived run does not depend on a sidecar that may be
            % edited after it.
            reference.source_segmentation=controller.SegmentationSource;
            reference.source_roi_transfer=controller.RoiTransfer;
            if ~isempty(controller.LuminosApp)
                reference.luminos_settings_snapshot= ...
                    adaptive_optopatch.snapshot_luminos_settings(controller.LuminosApp);
            else
                reference.luminos_settings_snapshot=struct([]);
            end
            [liveScanner,controller.ScannerWarning]= ...
                adaptive_optopatch.get_live_scanner_calibration(controller.LuminosApp);
            if isempty(liveScanner)
                [persistedScanner,persistedWarning]=persisted_scanner_calibration();
                if ~isempty(persistedScanner)
                    liveScanner=persistedScanner;
                    controller.ScannerWarning="";
                elseif strlength(persistedWarning)>0
                    controller.ScannerWarning= ...
                        controller.ScannerWarning+" "+persistedWarning;
                end
            end
            scannerSampleRate=200000;
            if ~isempty(liveScanner)
                reference.scanner=liveScanner;
                scannerSampleRate=liveScanner.sample_rate;
            elseif isfield(reference,"scanner") && ...
                    isfield(reference.scanner,"raw_archive") && ...
                    isfield(reference.scanner.raw_archive,"sample_rate")
                scannerSampleRate=double(reference.scanner.raw_archive.sample_rate);
            end
            targets=adaptive_optopatch.build_target_bundle(reference, ...
                "SpiralRadiusUm",parameters.spiral_radius_um, ...
                "SpiralDensityPointsPerVolt",parameters.spiral_density_points_per_volt, ...
                "PulseDurationMs",options.PulseDurationMs, ...
                "ScannerSampleRateHz",scannerSampleRate, ...
                "OrangeExpansionPixels",parameters.orange_expansion_pixels, ...
                "BlueMaskAdjustmentPixels",parameters.blue_mask_adjustment_pixels);
        end

        function fovState=cellDecisionState(controller)
            %CELLDECISIONSTATE The per-cell decision record, and nothing else.
            %   currentFovState() WITHOUT the spatial artifacts, for the
            %   mutators that change a decision about a cell rather than its
            %   geometry.
            %
            %   WHY IT EXISTS. currentFovState builds a whole FOV: it
            %   rasterises every soma with poly2mask over the full reference
            %   image, constructs the reference model, archives every Luminos
            %   device through snapshot_luminos_settings, reads the live
            %   scanner calibration, and builds the complete Blue/Orange/2P
            %   target bundle - which it then throws away, because only
            %   `reference` is kept. Every Record tick, every Stim tick and
            %   every per-cell Blue voltage paid for all of it. On a rig that
            %   is device traffic behind a keystroke.
            %
            %   None of that work can change what a decision edit produces. A
            %   decision is recorded against a cell_id, and the only thing
            %   these mutators need to be current about is WHICH CELLS EXIST
            %   - which is FovGeometry.cell_ids, already in memory.
            %
            %   WHAT IT RETURNS is shaped like the part of a FOV state that
            %   its consumers actually read. merge_reference_cell_state and
            %   cell_state_for_id both take `.cells` and the seven decision
            %   fields and nothing more, so CellState may hold this in place
            %   of a full bundle. Saving a FOV still builds the complete
            %   artifact, at save time, from currentFovState.
            %
            %   IT IS ALSO SIDE-EFFECT FREE, which currentFovState is not:
            %   buildSpatialArtifacts reassigns ScannerWarning, so editing a
            %   voltage could change the scanner warning the tab displays.
            ids=reshape(string(controller.FovGeometry.cell_ids),1,[]);
            defaults=struct("cell_id","", ...
                "recording_enabled",true,"stimulation_enabled",true, ...
                "selected_blue_voltage_v",NaN, ...
                "calibration_notes","","calibration_acquisition","", ...
                "blue_calibration",struct([]), ...
                "blue_calibration_history",struct([]));
            carried=["recording_enabled","stimulation_enabled", ...
                "selected_blue_voltage_v","calibration_notes", ...
                "calibration_acquisition","blue_calibration", ...
                "blue_calibration_history"];

            previous=controller.CellState;
            previousIds=strings(1,0);
            if ~isempty(previous) && isfield(previous,"cells") && ...
                    ~isempty(previous.cells)
                previousIds=string({previous.cells.cell_id});
            end

            if isempty(ids)
                cells=repmat(defaults,1,0);
            else
                cells=repmat(defaults,1,numel(ids));
            end
            for k=1:numel(ids)
                cells(k).cell_id=ids(k);
                % A cell the controller has not seen before keeps the
                % defaults; one it has keeps every decision already recorded
                % about it, including calibration provenance and history.
                index=find(previousIds==ids(k),1);
                if isempty(index), continue; end
                for name=carried
                    if isfield(previous.cells,name)
                        cells(k).(name)=previous.cells(index).(name);
                    end
                end
            end

            fovState=struct("schema_version","2.0.0","cells",cells);
            % update_cell_eligibility and update_cell_calibration mirror the
            % edited cells back onto reference.cells, so the field has to be
            % here for them to write through.
            fovState.reference=struct("cells",cells);
        end

        function fovState=currentFovState(controller)
            %CURRENTFOVSTATE Canonical schema-2 FOV state for the current session.
            [reference,~]=controller.buildSpatialArtifacts();
            parameters=controller.PlanParameters;
            fovState=adaptive_optopatch.create_fov_state(reference, ...
                controller.FovGeometry.polygons, ...
                "StimulationMode",parameters.stimulation_mode, ...
                "MicronsPerPixel",parameters.microns_per_pixel, ...
                "SpiralRadiusUm",parameters.spiral_radius_um, ...
                "SpiralDensityPointsPerVolt",parameters.spiral_density_points_per_volt, ...
                "OrangeExpansionPixels",parameters.orange_expansion_pixels, ...
                "BlueMaskAdjustmentPixels",parameters.blue_mask_adjustment_pixels);
            if ~isempty(controller.CellState)
                fovState=merge_cell_state(fovState,controller.CellState);
            end
            fovState.next_cell_index=max(double(fovState.next_cell_index), ...
                controller.FovGeometry.next_cell_index);
        end

        function session=buildSessionState(controller)
            parameters=controller.PlanParameters;
            session=struct;
            session.schema_version="0.3.0";
            session.created_at=string(datetime("now","TimeZone","local"));
            session.source_directory=controller.ReferenceInfo.snapshot_directory;
            session.source_snapshot=controller.ReferenceInfo.snapshot_path;
            session.image_size=size(controller.ReferenceImage);
            session.roi_positions=controller.FovGeometry.polygons;
            session.source_segmentation=controller.SegmentationSource;
            session.parameters=struct( ...
                "stimulation_mode",parameters.stimulation_mode, ...
                "microns_per_pixel",parameters.microns_per_pixel, ...
                "spiral_radius_um",parameters.spiral_radius_um, ...
                "spiral_density_points_per_volt",parameters.spiral_density_points_per_volt, ...
                "orange_expansion_pixels",parameters.orange_expansion_pixels, ...
                "blue_mask_adjustment_pixels",parameters.blue_mask_adjustment_pixels, ...
                "screen_repeats",parameters.screen_repeats, ...
                "pulse_count",parameters.pulse_count, ...
                "pulse_duration_ms",parameters.pulse_duration_ms, ...
                "dark_interval_min_ms",parameters.dark_interval_min_ms, ...
                "dark_interval_max_ms",parameters.dark_interval_max_ms, ...
                "pre_delay_ms",parameters.pre_delay_ms, ...
                "post_delay_ms",parameters.post_delay_ms);
        end

        function [reference,targets,manifest]=buildScreenPlanningArtifacts(controller)
            %BUILDSCREENPLANNINGARTIFACTS Standalone connectivity-screen plan.
            parameters=controller.PlanParameters;
            [reference,targets]=controller.buildSpatialArtifacts( ...
                "PulseDurationMs",parameters.pulse_duration_ms);
            definition=adaptive_optopatch.generate_screen_protocol( ...
                "PulseCount",parameters.pulse_count, ...
                "PulseDurationMs",parameters.pulse_duration_ms, ...
                "DarkIntervalMs",[parameters.dark_interval_min_ms ...
                    parameters.dark_interval_max_ms], ...
                "PreDelayMs",parameters.pre_delay_ms, ...
                "PostDelayMs",parameters.post_delay_ms,"RandomSeed",1);
            template=definition.acquisitions;
            definition.acquisitions=repmat(template,parameters.screen_repeats,1);
            for repeat=1:parameters.screen_repeats
                definition.acquisitions(repeat).acquisition_id=compose( ...
                    "screen_repeat_%03d",repeat);
            end
            fovState=controller.currentFovState();
            reference=fovState.reference;
            defaults=struct("command_voltage_v",NaN, ...
                "pulse_duration_s",parameters.pulse_duration_ms/1000, ...
                "blue_mask_adjustment_pixels",parameters.blue_mask_adjustment_pixels, ...
                "orange_expansion_pixels",parameters.orange_expansion_pixels, ...
                "spiral_radius_um",parameters.spiral_radius_um, ...
                "spiral_density_points_per_volt",parameters.spiral_density_points_per_volt);
            manifest=adaptive_optopatch.build_manifest(reference,targets,definition, ...
                "Mode",parameters.stimulation_mode,"FovState",fovState, ...
                "GuiDefaults",defaults,"OutputPrefix","connectivity_screen");
        end

        function plan=buildPlan(controller)
            %BUILDPLAN Editable state resolved into a complete run plan.
            if isempty(controller.Protocol)
                error("adaptive_optopatch:PulseProtocolRequired", ...
                    "Load a validated pulse_protocol.mat before previewing or running.");
            end
            parameters=controller.PlanParameters;
            protocol=adaptive_optopatch.normalize_protocol(controller.Protocol);
            % The rig's commissioning measurements as they are NOW, so an
            % edited rig_settings.local.json counts at the next Update plan.
            controller.OnePhotonProfile=adaptive_optopatch.with_rig_local_settings( ...
                controller.OnePhotonProfile);
            % INDEXED, NOT ITERATED OVER THE ARRAY ITSELF. `for x = array`
            % walks COLUMNS, so a 1xN acquisition array gives N scalar
            % iterations and an Nx1 array gives ONE iteration carrying all N
            % - after which acquisition.events is a comma-separated list and
            % everything downstream fails somewhere unrelated. Generators are
            % not required to return a particular orientation, and reshaping
            % their output to work around this only moves the assumption.
            % The shortest light event, which is what every spiral must be
            % able to complete inside. Shared with currentPulseDurationMs
            % so the bundle a preview is drawn from and the bundle the plan
            % executes are built at the same duration.
            representativePulseMs= ...
                adaptive_optopatch.representative_pulse_duration_ms(protocol,5);
            [~,targets]=controller.buildSpatialArtifacts( ...
                "PulseDurationMs",representativePulseMs);
            fovState=controller.currentFovState();
            reference=fovState.reference;
            guiDefaults=struct("command_voltage_v",NaN, ...
                "pulse_duration_s",representativePulseMs/1000, ...
                "blue_mask_adjustment_pixels",parameters.blue_mask_adjustment_pixels, ...
                "orange_expansion_pixels",parameters.orange_expansion_pixels, ...
                "spiral_radius_um",parameters.spiral_radius_um, ...
                "spiral_density_points_per_volt",parameters.spiral_density_points_per_volt);
            [manifest,resolvedProtocols]=adaptive_optopatch.build_manifest( ...
                reference,targets,protocol, ...
                "OutputPrefix",string(protocol.protocol_id), ...
                "CurrentObisPowerW",controller.currentObisPowerW(), ...
                "FovState",fovState,"GuiDefaults",guiDefaults);
            % THE DARK START, put into every acquisition here, once, so the
            % preview, preflight, the frozen manifest, the runner and the
            % archive all read one schedule (apply_startup_dark_schedule).
            % Resolved against the timing the acquisition will run on; when
            % that cannot be established the schedules stay as resolved and
            % preflight refuses the plan with startupDark.issues.
            startupDark=adaptive_optopatch.startup_dark_timing( ...
                controller.OnePhotonProfile,controller.liveGlobalProps());
            if startupDark.required && startupDark.ready
                for trialIndex=1:height(manifest.trials)
                    shifted=adaptive_optopatch.apply_startup_dark_schedule( ...
                        manifest.trials.pulse_schedule{trialIndex},startupDark);
                    manifest.trials.pulse_schedule{trialIndex}=shifted;
                    manifest.trials.acquisition_duration_s(trialIndex)= ...
                        shifted.acquisition_duration_s;
                end
                for protocolIndex=1:numel(resolvedProtocols)
                    resolvedProtocols{protocolIndex}= ...
                        adaptive_optopatch.apply_startup_dark_schedule( ...
                        resolvedProtocols{protocolIndex},startupDark);
                end
            end
            if ~rig_has_two_photon_path(controller.OnePhotonProfile) && ...
                    string(parameters.stimulation_mode)=="2p_spiral"
                advisory=struct("code","stimulation_mode_not_available", ...
                    "message","This FOV is saved in 2P spiral mode, which the "+ ...
                    string(controller.OnePhotonProfile.rig_name)+" cannot "+ ...
                    "deliver. Its 1P DMD events run as planned and the spiral "+ ...
                    "settings are ignored; set Stimulation mode to 1P DMD to "+ ...
                    "save it that way.","cell_id","", ...
                    "previous_value","2p_spiral","current_value","1p_dmd");
                manifest.advisories=[reshape(manifest.advisories,1,[]) advisory];
            end
            session=controller.buildSessionState();
            legacyTimingFields=["screen_repeats","pulse_count","pulse_duration_ms", ...
                "dark_interval_min_ms","dark_interval_max_ms", ...
                "pre_delay_ms","post_delay_ms"];
            for field=legacyTimingFields
                if isfield(session.parameters,field)
                    session.parameters=rmfield(session.parameters,field);
                end
            end
            session.pulse_protocol_path=controller.ProtocolPath;
            session.pulse_protocol_id=string(protocol.protocol_id);
            session.pulse_protocol_summary=controller.ProtocolSummary;
            session.run_controls=controller.captureRunControls();
            plan=struct("schema_version","1.0.0", ...
                "built_at",string(datetime("now","TimeZone","local")), ...
                "software",adaptive_optopatch.software_provenance(), ...
                "reference",reference,"targets",targets,"fov_state",fovState, ...
                "protocol_definition",protocol,"protocol",protocol, ...
                "resolved_protocols",{resolvedProtocols}, ...
                "manifest",manifest,"session",session, ...
                "advisories",manifest.advisories, ...
                "startup_dark",startupDark);
        end

        function props=liveGlobalProps(controller)
            %LIVEGLOBALPROPS The Waveforms-tab timing an inheriting rig will run on.
            %   Read-only. Empty without a live Luminos or before a protocol
            %   is loaded, which startup_dark_timing reports as not ready.
            props=struct([]);
            if isempty(controller.LuminosApp), return; end
            try
                daq=controller.LuminosApp.getDevice("DAQ","displayWarning",false);
                if isscalar(daq) && isstruct(daq.global_props) && ...
                        ~isempty(fieldnames(daq.global_props))
                    props=daq.global_props;
                end
            catch
            end
        end

        function protocols=resolvedProtocolsForPreview(controller)
            %RESOLVEDPROTOCOLSFORPREVIEW Acquisitions the target preview draws.
            protocols={};
            if isempty(controller.Protocol), return; end
            protocols=controller.buildPlan().resolved_protocols;
        end

        function value=currentPulseDurationMs(controller)
            %CURRENTPULSEDURATIONMS Representative pulse duration for previews.
            %   THE SAME RULE buildPlan SIZES ITS BUNDLE BY. It used to be
            %   the first event's duration while buildPlan used the
            %   shortest, so with a non-uniform protocol an operator aimed
            %   with spiral geometry built at one duration and ran geometry
            %   built at another.
            value=controller.PlanParameters.pulse_duration_ms;
            if isempty(controller.Protocol), return; end
            protocol=adaptive_optopatch.normalize_protocol(controller.Protocol);
            value=adaptive_optopatch.representative_pulse_duration_ms( ...
                protocol,value);
        end

        function preview=spatialPreview(controller,mode,options)
            %SPATIALPREVIEW Canonical targeting geometry, as outlines to draw.
            %   The same preview the MATLAB planning window draws with
            %   "Preview targets", in the same coordinates, computed by the
            %   same canonical code: buildSpatialArtifacts for the target
            %   bundle, build_target_preview for the masks and spiral
            %   specifications - which derive Blue masks through
            %   apply_blue_mask_adjustment and 2P geometry through
            %   apply_acquisition_parameters when a protocol is loaded - and
            %   generate_spiral_preview for the scan path itself.
            %
            %   What is returned is OUTLINES, not masks: bwboundaries of the
            %   same logical masks the GUI plots, in snapshot-intrinsic
            %   pixels, so a frontend draws the boundary MATLAB computed
            %   rather than rasterising or eroding anything itself. Nothing
            %   here reconstructs erosion, expansion or spiral geometry
            %   outside the canonical functions.
            %
            %   READ ONLY AND HARDWARE-INERT. It builds artifacts in memory
            %   and measures them. No mask is programmed, no scanner moves,
            %   no DAQ output is written, and the controller's canonical
            %   state is unchanged - including ScannerWarning, which
            %   buildSpatialArtifacts refreshes and which is restored here
            %   and reported in the payload instead, so that asking for a
            %   preview cannot change what the state poll says.
            %
            %   IT ANSWERS "WHAT GEOMETRY EXISTS FOR THIS FIELD OF VIEW",
            %   NOT "WHAT WILL RUN". Those are different questions and this
            %   used to answer the second one while being asked the first.
            %
            %   It called resolvedProtocolsForPreview(), which is buildPlan()
            %   - the whole execution planner - and then drew only the cells
            %   the resolved acquisitions addressed. resolve_protocol selects
            %   targets with `if ~stimulation_enabled, continue`, so
            %   unticking Stim on a cell made its Blue mask VANISH from the
            %   picture an operator aims with, and loading a protocol removed
            %   geometry that had been visible a moment earlier. With no
            %   protocol loaded it already drew every cell, which is the
            %   behaviour that was correct all along.
            %
            %   So there is no protocol resolution here at all now. The
            %   inputs are the reference, the soma polygons and the spatial
            %   settings, and the output is every drawn ROI's geometry. It
            %   cannot raise NoAcceptedTargets, and it answers normally with
            %   a protocol loaded, with none loaded, and with no cell
            %   Stim-enabled.
            %
            %   WHAT WILL RUN is answered by waveformPreview and by
            %   plan_summary, which are derived from the PREPARED plan and
            %   say so.
            %
            %   Each outline still CARRIES its cell's decisions, so a view
            %   can show which cells are selected without geometry being the
            %   thing that disappears.
            arguments
                controller
                mode (1,1) string ...
                    {mustBeMember(mode,["1p_dmd","2p_spiral"])}
                % Uncommitted spatial values to draw with. See
                % buildSpatialArtifacts; nothing is committed.
                options.SpatialOverrides struct = struct([])
            end
            preview=struct("schema_version","1.0.0","mode",mode, ...
                "available",false,"message","","source","", ...
                "coordinate_space","snapshot_intrinsic_pixels", ...
                "image_size",controller.referenceImageSize(), ...
                "reference_revision",controller.ReferenceRevision, ...
                "revision",controller.Revision,"scanner_warning","");
            preview.blue=empty_outline_array();
            preview.orange=empty_outline_array();
            preview.spiral=empty_spiral_array();
            if isempty(controller.ReferenceImage)
                preview.message="Load a reference FOV to preview targeting.";
                return
            end
            if isempty(controller.FovGeometry.polygons)
                preview.message="Draw at least one soma to preview targeting.";
                return
            end
            warningBefore=controller.ScannerWarning;
            restore=onCleanup(@()set_scanner_warning(controller,warningBefore));
            [~,targets]=controller.buildSpatialArtifacts( ...
                "PulseDurationMs",controller.currentPulseDurationMs(), ...
                "Parameters",spatial_overrides(options.SpatialOverrides));
            % NO ResolvedProtocols. See the note above: this is the FOV's
            % geometry, and the protocol has no say in which cells have any.
            canonical=adaptive_optopatch.build_target_preview(targets,mode, ...
                "ScannerTransform",targets.scanner_transform, ...
                "ScannerSampleRateHz",targets.parameters.scanner_sample_rate_hz);
            preview.available=true;
            preview.source="fov_geometry";
            preview.scanner_warning=controller.ScannerWarning;
            decisions=target_decisions(targets);
            for k=1:numel(canonical.orange)
                preview.orange(end+1,1)=mask_outline( ...
                    canonical.orange(k).mask,canonical.orange(k).cell_id, ...
                    "expansion_pixels", ...
                    canonical.orange(k).expansion_pixels,decisions);
            end
            for k=1:numel(canonical.blue)
                preview.blue(end+1,1)=mask_outline( ...
                    canonical.blue(k).mask,canonical.blue(k).cell_id, ...
                    "adjustment_pixels", ...
                    canonical.blue(k).adjustment_pixels,decisions);
            end
            for k=1:numel(canonical.spiral)
                preview.spiral(end+1,1)= ...
                    spiral_geometry(canonical.spiral(k));
            end
        end

        function preview=waveformPreview(controller,options)
            %WAVEFORMPREVIEW Plotting-ready commands for the frozen-shape plan.
            %   The same thing the MATLAB planning window's Preview button
            %   plots, produced by the same canonical code and handed over
            %   as numbers instead of drawn into an axes:
            %
            %     2p_spiral   build2pPreviewWaveforms, which is
            %                 build_2p_plan_preview -> build_2p_trial_waveforms:
            %                 the galvo X and Y commands and the Pockels
            %                 command, in volts, at the scanner sample rate.
            %
            %     1p_dmd      flatten_pulse_schedule on the resolved
            %                 acquisition, rendered as the mod488 step trace
            %                 the GUI plots, plus every event's target,
            %                 timing and command voltage.
            %
            %   No schedule resolution, no waveform synthesis and no
            %   attenuation happens anywhere but in those functions. A
            %   frontend receives samples and draws them.
            %
            %   READ ONLY AND HARDWARE-INERT. Both paths resolve hardware
            %   with ApplyCalibration=false - the live scanner's targeting
            %   transform is never overwritten - and neither writes a DAQ
            %   output, programs a DMD, moves a scanner nor touches a
            %   shutter. Nothing is committed and no revision is bumped.
            %
            %   Only the channels the canonical preview produces are
            %   reported. Orange illumination and the camera trigger are not
            %   among them: those are built by
            %   build_luminos_1p_waveform_config and
            %   build_luminos_2p_waveform_config at execution setup, against
            %   live devices, and a read-only preview does not manufacture
            %   stand-ins for them. The acquisition duration every channel
            %   is drawn against is reported instead.
            arguments
                controller
                %MAXIMUMPOINTS Samples per channel a view is asked to draw.
                options.MaximumPoints (1,1) double ...
                    {mustBePositive,mustBeInteger} = 4000
            end
            mode="event_sources";
            preview=struct("schema_version","1.0.0","available",false, ...
                "message","","mode",mode,"revision",controller.Revision, ...
                "acquisition_id","","protocol_id","", ...
                "duration_s",NaN,"sample_rate_hz",NaN, ...
                "decimation_step",1,"truncated",false, ...
                "window_s",[0 0],"time_s",[]);
            preview.channels=empty_channel_array();
            preview.events=empty_waveform_event_array();
            preview.targets=empty_target_summary_array();
            if isempty(controller.Protocol)
                preview.message="Load a pulse protocol to preview waveforms.";
                return
            end
            if isempty(controller.ReferenceImage) || ...
                    isempty(controller.FovGeometry.polygons)
                preview.message=["A reference FOV with at least one soma " ...
                    "is needed before a waveform can be resolved."];
                return
            end
            warningBefore=controller.ScannerWarning;
            restore=onCleanup(@()set_scanner_warning(controller,warningBefore));
            plan=controller.buildPlan();
            preview.protocol_id=string(plan.protocol.protocol_id);
            first=plan.manifest.trials.pulse_schedule{1};
            has1p=any(first.events.stimulation_source=="1p_dmd");
            has2p=any(first.events.stimulation_source=="2p_spiral");
            if has1p&&has2p, preview.mode="mixed";
            elseif has2p, preview.mode="2p_spiral";
            elseif has1p, preview.mode="1p_dmd"; else, preview.mode="none"; end
            if has2p
                preview=fill_2p_waveform_preview(preview, ...
                    controller.build2pPreviewWaveforms(plan),options.MaximumPoints);
                preview.acquisition_id=string(first.acquisition_id);
                if has1p
                    preview=add_1p_channels_to_dense_preview(preview,first, ...
                        plan.targets,controller.OnePhotonProfile.rig_name=="Spinning_Upright");
                end
            elseif has1p
                preview=fill_1p_waveform_preview(preview,plan, ...
                    options.MaximumPoints);
                if isfield(first,"startup_dark")
                    preview.startup_dark=first.startup_dark;
                    preview.message=sprintf(['The first %.4g s (%d samples, at ' ...
                        'least %.3f s physical) are a dark start: camera and DAQ ' ...
                        'run with %s; the protocol follows unchanged.'], ...
                        first.startup_dark.dark_nominal_s, ...
                        first.startup_dark.dark_samples, ...
                        first.startup_dark.minimum_physical_dark_s, ...
                        first.startup_dark.dark_illumination);
                end
            else
                preview.message="The first acquisition contains only null events.";
            end
            preview.available=true;
        end

        function configuration=sendOrangeRecordingMask(controller)
            [~,targets]=controller.buildSpatialArtifacts();
            configuration=adaptive_optopatch.prepare_luminos_orange_mask( ...
                controller.LuminosApp,targets,"DryRun",false);
            controller.setStatus(sprintf(['Sent Orange recording mask to %s: ' ...
                '%d cells, expansion %d px. Canonical ROIs were unchanged.'], ...
                configuration.dmd_name,configuration.recording_cell_count, ...
                configuration.orange_expansion_pixels));
        end

        function report=preflightPlan(controller,plan)
            %PREFLIGHTPLAN Reject concrete execution incompatibilities.
            issues=strings(0,1);
            accountingReports={};
            parameters=controller.PlanParameters;
            for k=1:height(plan.manifest.trials)
                preflight=adaptive_optopatch.preflight_trial( ...
                    plan.targets,plan.manifest.trials(k,:), ...
                    "RequireConfirmedLiveProtocol",false, ...
                    "LiveProtocolConfirmed",true, ...
                    "Advisories",plan.manifest.advisories);
                issues=[issues;preflight.issues(:)]; %#ok<AGROW>
            end
            % WHICH MODALITY'S HARDWARE THIS PLAN NEEDS, asked once and in
            % the one place that owns the question. Event counts are not the
            % answer: a blanket recruitment sweep targets no cell, so it has
            % no 1P events, and it still drives DMD_Blue, mod488 and the 488
            % shutter. manifest_execution_route decides which runner will
            % execute the manifest, so preflight resolving a different
            % modality's hardware than the runner uses is the bug to avoid.
            route=adaptive_optopatch.manifest_execution_route(plan.manifest.trials);
            has1p=route.has_one_photon;
            has2p=route.has_two_photon;
            if has2p && controller.OnePhotonProfile.rig_name=="Spinning_Upright"
                issues(end+1)="Spinning_Upright has no declared 2P stimulation path.";
            end
            oneHardware=struct([]); twoHardware=struct([]);
            if has2p
                bundleReport=adaptive_optopatch.validate_2p_planning_bundle(plan.targets);
                issues=[issues;bundleReport.issues(:)];
            end
            if isfield(plan,"startup_dark") && plan.startup_dark.required && ...
                    ~plan.startup_dark.ready
                issues=[issues;plan.startup_dark.issues(:)];
            end
            if isempty(issues) && has1p
                oneHardware=adaptive_optopatch.resolve_luminos_1p_hardware( ...
                    controller.LuminosApp,controller.OnePhotonProfile);
                issues=[issues;adaptive_optopatch.rig_timing_issues( ...
                    controller.OnePhotonProfile,oneHardware)];
                for rowIndex=1:height(plan.manifest.trials)
                    resolved=plan.manifest.trials.pulse_schedule{rowIndex};
                    if isfield(resolved,"startup_dark") && ...
                            ~(resolved.startup_dark.prestimulus_lit_samples>=1)
                        issues(end+1)=sprintf(['Acquisition %s has no lit imaging ' ...
                            'before its first pulse: the protocol starts stimulating ' ...
                            'at its time zero, right after the %.3f s dark start. ' ...
                            'Give the protocol a pre-stimulus delay.'], ...
                            string(resolved.acquisition_id), ...
                            resolved.startup_dark.required_dark_s); %#ok<AGROW>
                    end
                end
            end
            if isempty(issues) && has2p
                twoHardware=adaptive_optopatch.resolve_luminos_2p_hardware( ...
                    controller.LuminosApp,"ApplyCalibration",false);
            end
            if isempty(issues) && ~has1p && ~has2p
                % Nothing to resolve hardware for. Said plainly rather than
                % reaching into an empty struct for a camera.
                issues(end+1)="This plan commands no 1P or 2P stimulation, "+ ...
                    "so there is no stimulation hardware to validate it against.";
            end
            if isempty(issues)
                if has1p, hardware=oneHardware; else, hardware=twoHardware; end
                adaptive_optopatch.validate_camera_geometry(hardware.voltage_camera,plan.targets);
                for rowIndex=1:height(plan.manifest.trials)
                    resolved=plan.manifest.trials.pulse_schedule{rowIndex};
                    oneRows=resolved.events.stimulation_source=="1p_dmd";
                    twoRows=resolved.events.stimulation_source=="2p_spiral";
                    sequencePlan=struct([]); waveforms=struct([]);
                    % Outside any(oneRows): a blanket acquisition has a DMD
                    % sequence even when no row targets a cell, and preflight
                    % must measure the waveform the runner will install, not
                    % the unmodulated one an empty plan would produce.
                    blanket=adaptive_optopatch.blanket_depolarization_spec(resolved);
                    if any(oneRows) || blanket.enabled
                        ids=unique(resolved.events.target_cell_id(oneRows));
                        varies=any(resolved.events.blue_mask_adjustment_pixels(oneRows)~= ...
                            plan.targets.parameters.blue_mask_adjustment_pixels);
                        if ~adaptive_optopatch.is_simultaneous_protocol(resolved) && ...
                                (blanket.enabled || any(twoRows) || numel(ids)>1 || varies || ...
                                isfield(resolved,"mask_groups"))
                            sequencePlan=adaptive_optopatch.build_dmd_sequence_plan( ...
                                resolved,plan.targets,"HoldPatternUntilTrigger", ...
                                controller.OnePhotonProfile.rig_name=="Spinning_Upright", ...
                                "SampleRateHz",planned_sample_rate_hz( ...
                                    controller.OnePhotonProfile,oneHardware), ...
                                "CameraFramePeriodS",planned_frame_period_s( ...
                                    controller.OnePhotonProfile, ...
                                    oneHardware.voltage_camera));
                            % Capacity is a live-device property. Validate it
                            % during Update Plan, before Run can upload or arm
                            % anything; prepare_luminos_dmd_sequence remains
                            % the single authority for the capacity formula.
                            adaptive_optopatch.prepare_luminos_dmd_sequence( ...
                                oneHardware.dmd,sequencePlan,"DryRun",true);
                        end
                    end
                    if any(twoRows)
                        index=unique(resolved.events.target_index(twoRows));
                        target=plan.targets.targets(index(1));
                        waveforms=adaptive_optopatch.build_2p_trial_waveforms( ...
                            resolved,target,plan_targeting_transform(plan), ...
                            "SampleRateHz",planned_sample_rate_hz( ...
                                controller.OnePhotonProfile,twoHardware), ...
                            "MaximumVelocityVPerS",parameters.maximum_velocity_v_per_s, ...
                            "MaximumAccelerationVPerS2",parameters.maximum_acceleration_v_per_s2);
                    end
                    % Preflight measures the configuration the RUNNER will
                    % install, so it builds the same profile-derived timing
                    % rather than reading whatever the live DAQ is carrying.
                    plannedProps=hardware.daq.global_props;
                    % hardware is the 2P struct on a pure-2P plan, and that
                    % resolver reports no ownership flag of its own, so the
                    % profile is asked directly rather than the struct.
                    if isfield(controller.OnePhotonProfile.daq,"sample_rate_hz")
                        plannedProps=adaptive_optopatch.build_luminos_global_props( ...
                            controller.OnePhotonProfile, ...
                            resolved.acquisition_duration_s);
                    end
                    % With the Orange recording voltage this plan carries,
                    % so preflight refuses an unset or out-of-range one
                    % here rather than at arming time.
                    plannedProfile=profile_with_orange_voltage( ...
                        controller.OnePhotonProfile,parameters);
                    [globalProps,wfmData]=adaptive_optopatch.build_luminos_mixed_waveform_config( ...
                        plannedProps,hardware.daq.wfm_data,resolved, ...
                        "DmdSequencePlan",sequencePlan,"TwoPhotonWaveforms",waveforms, ...
                        "OnePhotonProfile",plannedProfile, ...
                        "Manifest",adaptive_optopatch.stimulation_manifest_for_profile( ...
                            controller.OnePhotonProfile));
                    if any(oneRows)&&any(twoRows), modality="mixed";
                    elseif any(twoRows), modality="2p_spiral"; else, modality="1p_dmd"; end
                    accounting=adaptive_optopatch.account_stimulation_outputs( ...
                        globalProps,wfmData,"Modality",modality, ...
                        "Manifest",adaptive_optopatch.stimulation_manifest_for_profile( ...
                            controller.OnePhotonProfile), ...
                        "Context",sprintf("preflight trial %d",rowIndex));
                    accountingReports{end+1}=accounting; %#ok<AGROW>
                    issues=[issues;accounting.blocking(:)]; %#ok<AGROW>
                    onlyCameraIndex=0;
                    if controller.OnePhotonProfile.rig_name=="Spinning_Upright"
                        onlyCameraIndex=hardware.voltage_camera_index;
                    end
                    % Skipped entirely when AO owns the cadence. This check
                    % exists to prove the LIVE camera can be sized for the
                    % acquisition, and it refuses a camera that is neither
                    % DAQ-triggered nor able to size itself - which is now
                    % a state AO corrects at arming time rather than a
                    % reason to refuse the plan. Leaving it in would have
                    % made "the Camera tab is free-running" a blocker again
                    % by a different route.
                    if ~adaptive_optopatch.camera_cadence_for_profile( ...
                            controller.OnePhotonProfile).declared
                        preflight_camera_frames(hardware.cameras,globalProps.total_time, ...
                            any(twoRows)&&parameters.allow_camera_rate_override, ...
                            onlyCameraIndex);
                    end
                end
            end
            issues=unique(issues(strlength(issues)>0),"stable");
            report=struct("schema_version","0.2.0","passed",isempty(issues), ...
                "validated_at",string(datetime("now","TimeZone","local")), ...
                "mode","event_sources","issues",issues);
            % Accounting reaches the experimenter through the validation the
            % lifecycle already runs, rather than through a second status of
            % its own. Under report-only its unaccounted terminals arrive
            % here as advisories; what the code can prove unsafe arrived
            % above, in issues, and has already failed the plan.
            report.stimulation_accounting=accountingReports;
            report.stimulation_advisories=accounting_advisories(accountingReports);
            if ~report.passed
                error("adaptive_optopatch:UnifiedPlanValidationFailed", ...
                    "%s",strjoin(issues,newline));
            end
        end

        function report=preflightCurrentPlan(controller)
            report=controller.preflightPlan(controller.buildPlan());
        end

        function report=validateCurrentPlan(controller)
            plan=controller.buildPlan();
            report=controller.preflightPlan(plan);
            if ~report.passed, return; end
            messages=strings(0,1);
            if ~isempty(plan.advisories)
                messages=[messages;reshape(string({plan.advisories.message}),[],1)];
            end
            messages=[messages;report.stimulation_advisories(:)];
            if isempty(messages)
                controller.setStatus(["Configuration check passed. " ...
                    "Runs will rebuild and freeze current settings."]);
            else
                controller.setStatus([ ...
                    "Configuration check passed with nonblocking advisories:"; ...
                    messages]);
            end
        end

        function waveforms=build2pPreviewWaveforms(controller,plan)
            %BUILD2PPREVIEWWAVEFORMS Galvo/Pockels commands a view can plot.
            parameters=controller.PlanParameters;
            hardware=adaptive_optopatch.resolve_luminos_2p_hardware( ...
                controller.LuminosApp,"ApplyCalibration",false);
            rowIndex=find(plan.manifest.trials.twophoton_event_count>0,1);
            protocol=plan.manifest.trials.pulse_schedule{rowIndex};
            index=unique(protocol.events.target_index( ...
                protocol.events.stimulation_source=="2p_spiral"));
            target=plan.targets.targets(index(1));
            preview=adaptive_optopatch.build_2p_plan_preview( ...
                protocol,target,hardware,"ReleaseLevel","standard", ...
                "MaximumVelocityVPerS",parameters.maximum_velocity_v_per_s, ...
                "MaximumAccelerationVPerS2",parameters.maximum_acceleration_v_per_s2, ...
                "AllowCalibrationExtrapolation", ...
                    parameters.allow_calibration_extrapolation, ...
                "TargetingTransform",plan_targeting_transform(plan));
            waveforms=preview.waveforms;
        end

        % ---------------------------------------------------------------
        % Run lifecycle
        % ---------------------------------------------------------------
        function paths=freezeRun(controller,outputRoot)
            %FREEZERUN Archive the current controller state as the active run.
            arguments
                controller
                outputRoot (1,1) string = ""
            end
            controller.assertNotRunning("Freezing a run");
            plan=controller.buildPlan();
            controller.preflightPlan(plan);
            if strlength(outputRoot)==0, outputRoot=controller.defaultRunRoot(); end
            [plan,paths]=controller.saveExecutionBatch(plan,outputRoot,1,struct([]));
            % What this plan was built from, so a later edit can be seen to
            % have invalidated it. In memory with the plan rather than in
            % the bundle: it describes the controller's editable state at
            % freeze time, not the archived artifact, and the artifact is
            % already complete without it.
            plan.execution_inputs=controller.executionInputs();
            controller.ActiveRunPlan=plan;
            controller.ActiveRunFolder=paths.output_directory;
            controller.LastRun=struct([]);
            % A new plan has not been run. Progress is cleared here rather
            % than when a run ends, so a finished run keeps reporting the
            % count it reached instead of snapping back to zero the moment
            % the last acquisition lands.
            controller.RunProgress=struct([]);
            controller.EditableStateChanged=false;
            controller.LifecycleState="FROZEN";
            controller.setStatus("Frozen run plan created before acquisition:"+ ...
                newline+controller.ActiveRunFolder);
        end

        function paths=updatePlan(controller)
            %UPDATEPLAN Prepare the current experiment for execution.
            %   THE experimenter-facing preparation step, and deliberately
            %   nothing new: it is freezeRun, which already validates,
            %   resolves the protocol against the FOV, builds the targets,
            %   preflights the result, archives an immutable execution plan
            %   and makes it active. What this adds is the record of WHICH
            %   inputs that plan was built from, so that a later edit can
            %   be seen to have invalidated it.
            %
            %   It is called Update plan rather than Upload plan because it
            %   uploads nothing: no DMD pattern is programmed, no scanner
            %   moves and no DAQ output is written. Whatever hardware
            %   preparation an acquisition needs still happens inside the
            %   runners, unchanged.
            controller.assertNotRunning("Updating the plan");
            issues=controller.planBlockingIssues();
            if ~isempty(issues)
                error("adaptive_optopatch:PlanNotReady","%s", ...
                    strjoin(["The experiment is not ready to be prepared:";
                        issues],newline));
            end
            paths=controller.freezeRun();
            controller.setStatus(["Plan updated and ready to run.";
                controller.planSummaryText();
                controller.ActiveRunFolder]);
        end

        function paths=applyPlanDraft(controller,draft)
            %APPLYPLANDRAFT Commit an experimenter's draft and prepare a plan.
            %   THE COMMIT BOUNDARY. A frontend holds uncommitted edits -
            %   which cells to stimulate, which plan parameters to use - and
            %   the controller holds the committed configuration and the
            %   prepared plan. This is the one operation that moves the
            %   first into the second, and it is one operation deliberately:
            %   the experimenter pressed Update plan once, so either the
            %   whole draft is committed and a plan is prepared from it, or
            %   nothing about the committed configuration moves at all.
            %
            %   WHAT IT REPLACES. Sending the draft as several actions -
            %   one per plan parameter, then a batch of cell decisions, then
            %   update_plan - left a window in which the third parameter
            %   could be refused after the first two were kept and before
            %   any plan was compiled. The controller would then hold a
            %   configuration the experimenter never asked for and never
            %   saw, and no prepared plan describing it.
            %
            %   THE ORDER MATTERS:
            %
            %     1. validate the whole delta, mutating nothing
            %     2. apply it
            %     3. compile, which is buildPlan
            %     4. audit, which is preflightPlan
            %     5. archive and adopt
            %
            %   Steps 3-5 are updatePlan's, unchanged. Anything that throws
            %   in any of them restores the committed state this started
            %   from, revision included, so a refused draft can be fixed and
            %   sent again against the same revision it was built on.
            %
            %   THE ONE THING ROLLBACK CANNOT UNDO is a bundle already
            %   written to disk. saveExecutionBatch runs only after the
            %   audit has passed, so a refused plan writes nothing; a write
            %   that fails part way leaves a folder nothing points at, and
            %   the next successful Update plan allocates the next number
            %   rather than reusing it. That is the residual window and it
            %   is deliberately not closed here - doing so would mean
            %   deleting run artifacts on an error path, which is a worse
            %   thing to get wrong.
            %
            %   `draft` carries whichever of these it means to change:
            %     cells            struct array of per-cell decisions, as
            %                      setCellEligibilityBatch takes them
            %     plan_parameters  struct of canonical parameter values
            %   An absent or empty field changes nothing, so a draft that is
            %   empty in both is simply Update plan on the committed state.
            arguments
                controller
                draft (1,1) struct = struct()
            end
            controller.assertNotRunning("Updating the plan");

            % 1. Validate, mutating nothing. Unknown parameter names and
            %    uncoercible values are refused here rather than being
            %    silently dropped - setPlanParameters ignores what it does
            %    not recognise, which is right for restoring a saved bundle
            %    and wrong for a request from a frontend.
            parameters=struct();
            if isfield(draft,"plan_parameters") && ...
                    isstruct(draft.plan_parameters)
                incoming=draft.plan_parameters;
                for field=reshape(string(fieldnames(incoming)),1,[])
                    name=plan_parameter_name(field);
                    parameters.(name)=coerce_plan_value(name, ...
                        incoming.(field));
                end
            end

            cells=struct([]);
            if isfield(draft,"cells") && ~isempty(draft.cells)
                cells=draft.cells;
            end

            % 2-5. Apply, compile, audit, adopt - or put everything back.
            point=controller.captureCommitPoint();
            try
                if ~isempty(cells)
                    % All-or-nothing in its own right: every cell_id is
                    % resolved before any decision is kept.
                    controller.setCellEligibilityBatch(cells);
                end
                for name=reshape(string(fieldnames(parameters)),1,[])
                    controller.PlanParameters.(name)=parameters.(name);
                end
                if ~isempty(fieldnames(parameters))
                    controller.markEditableChanged();
                    controller.bumpRevision();
                end
                paths=controller.updatePlan();
            catch exception
                controller.restoreCommitPoint(point);
                rethrow(exception);
            end
        end

        function assertRunnable(controller)
            %ASSERTRUNNABLE Refuse anything but a prepared, current plan.
            %   The gate, on its own, so that the rule lives in exactly one
            %   place: runPreparedPlan calls it, legalActions reports the
            %   same answer through planStatus, and the action endpoint
            %   inherits both rather than re-deciding.
            status=controller.planStatus();
            if status=="ready", return; end
            error(plan_refusal_identifier(status),"%s", ...
                controller.planReadiness().message);
        end

        function run=runPreparedPlan(controller)
            %RUNPREPAREDPLAN Execute the prepared experiment, start to finish.
            %   ONE Run. It executes the whole prepared plan - every
            %   acquisition of it - and then repeats it as many times as
            %   the plan was prepared for. There is no experimenter-facing
            %   single-acquisition run: an operator who wants one cell
            %   deselects Stim on the others and updates the plan, which
            %   makes what runs visible in the summary beforehand rather
            %   than implicit in which button was pressed.
            %
            %   GATED HERE, not in a frontend. A plan that is absent,
            %   stale, unpreparable or already running is refused by the
            %   controller, so a direct endpoint call cannot do what a
            %   greyed-out button will not.
            controller.assertRunnable();
            % THE PREVIEW GOES BEFORE THE RUN TAKES THE DEVICE. A projected
            % recording mask holds a DMD ownership claim on DMD_Orange, and
            % the runner claims both DMDs for itself; two live claims on
            % one device is a state neither of them can release cleanly.
            % Cleared here rather than inside the runner so that the claim
            % the preview took is released by the code that took it, before
            % any acquisition machinery starts.
            controller.clearRecordingMask();
            % A completed plan is still a valid plan: with nothing changed,
            % Run means run it again. startNewBatch is the existing
            % transition for that - a sibling run folder from the same
            % frozen definition, with its own checkpoint - and is exactly
            % what the repeat loop already uses between repeats.
            if batch_is_complete(controller.currentBatchTrials())
                controller.startNewBatch();
            end
            run=controller.executeRepeatedBatches();
        end

        function summary=planSummary(controller)
            %PLANSUMMARY What the prepared plan will actually do.
            %   Derived from the prepared manifest, not from the editable
            %   state and not from anything a view could add up. The
            %   distinction that matters: a manifest ROW is one acquisition
            %   (build_manifest sets one_acquisition_per_row), and an
            %   acquisition contains many events, so events are neither
            %   acquisitions nor pulses per cell.
            summary=struct("schema_version","1.0.0","prepared",false, ...
                "stimulating_cell_count",0,"acquisitions_per_repeat",0, ...
                "repeats",double(controller.PlanParameters.repeat_batch_count), ...
                "total_acquisitions",0,"light_event_count",0, ...
                "onephoton_event_count",0,"twophoton_event_count",0, ...
                "onephoton_acquisition_count",0,"twophoton_acquisition_count",0, ...
                "mixed_acquisition_count",0, ...
                "acquisition_duration_s",NaN,"protocol_id","", ...
                "stimulating_cell_ids",strings(0,1));
            plan=controller.ActiveRunPlan;
            if isempty(plan) || ~isfield(plan,"manifest"), return; end
            trials=plan.manifest.trials;
            summary.prepared=true;
            summary.protocol_id=string(plan.manifest.source_protocol_id);
            summary.acquisitions_per_repeat=height(trials);
            summary.repeats=prepared_repeat_count(plan, ...
                controller.PlanParameters.repeat_batch_count);
            summary.total_acquisitions= ...
                summary.acquisitions_per_repeat*summary.repeats;
            summary.acquisition_duration_s= ...
                sum(double(trials.acquisition_duration_s));
            % Which cells actually receive light, read off the resolved
            % schedules rather than off the eligibility checkboxes: a cell
            % can be enabled and still not be addressed by the protocol.
            cells=strings(0,1); lightEvents=0;
            for k=1:height(trials)
                events=trials.pulse_schedule{k}.events;
                illuminated=~events.is_null;
                lightEvents=lightEvents+sum(illuminated);
                if adaptive_optopatch.is_simultaneous_protocol(trials.pulse_schedule{k})
                    cells=[cells;trials.pulse_schedule{k}.simultaneous_target_cell_ids(:)]; %#ok<AGROW>
                else
                    cells=[cells;adaptive_optopatch.event_cell_ids( ...
                        trials.pulse_schedule{k},illuminated)]; %#ok<AGROW>
                end
            end
            summary.stimulating_cell_ids=unique(cells,"stable");
            summary.stimulating_cell_count=numel(summary.stimulating_cell_ids);
            summary.light_event_count=lightEvents;
            summary.onephoton_event_count=sum(trials.onephoton_event_count);
            summary.twophoton_event_count=sum(trials.twophoton_event_count);
            summary.onephoton_acquisition_count=sum(trials.onephoton_event_count>0);
            summary.twophoton_acquisition_count=sum(trials.twophoton_event_count>0);
            summary.mixed_acquisition_count=sum(trials.has_mixed_sources);
        end

        function line=planSummaryText(controller)
            %PLANSUMMARYTEXT One line of the summary, for the status area.
            summary=controller.planSummary();
            if ~summary.prepared, line="No plan is prepared."; return; end
            line=sprintf(['%d stimulating cells, %d acquisitions per ' ...
                'repeat, %d repeats, %d acquisitions in total.'], ...
                summary.stimulating_cell_count, ...
                summary.acquisitions_per_repeat,summary.repeats, ...
                summary.total_acquisitions);
        end

        function progress=runProgress(controller,summary,trials)
            %RUNPROGRESS How far one press of Run has got.
            %   Counted in ACQUISITIONS across every repeat, because that
            %   is the unit an operator watches. The repeat loop records
            %   which repeat is in flight; the acquisitions completed
            %   within it come from the runner's own per-acquisition
            %   reports, and from the batch checkpoint only when this
            %   session did not run the batch itself (a resume).
            arguments
                controller
                % Passed in by getState, which already has it.
                summary = []
                % Likewise: the current batch's trials, when the caller has
                % already read them. Only the resume fallback below uses it,
                % so it is usually not read at all.
                trials = []
            end
            if isempty(summary), summary=controller.planSummary(); end
            progress=struct("schema_version","1.0.0","running",false, ...
                "stop_requested",controller.StopRequested, ...
                "repeat_index",0, ...
                "repeat_count",summary.repeats, ...
                "acquisitions_per_repeat",summary.acquisitions_per_repeat, ...
                "completed_acquisitions",0, ...
                "total_acquisitions",summary.total_acquisitions, ...
                "current_acquisition",0, ...
                "current_trial_id",NaN, ...
                "current_status","", ...
                "experiment_directory","");
            if isempty(controller.RunProgress), return; end
            progress.running=controller.LifecycleState=="RUNNING";
            progress.repeat_index=double(controller.RunProgress.repeat_index);
            progress.repeat_count=double(controller.RunProgress.repeat_count);
            progress.acquisitions_per_repeat= ...
                double(controller.RunProgress.acquisitions_per_repeat);
            progress.total_acquisitions= ...
                progress.acquisitions_per_repeat*progress.repeat_count;
            completedBefore=(progress.repeat_index-1)* ...
                progress.acquisitions_per_repeat;
            progress.current_acquisition= ...
                run_progress_field(controller.RunProgress,"current_acquisition",0);
            progress.current_trial_id= ...
                run_progress_field(controller.RunProgress,"current_trial_id",NaN);
            progress.current_status= ...
                string(run_progress_field(controller.RunProgress,"current_status",""));
            progress.experiment_directory= ...
                string(run_progress_field(controller.RunProgress,"experiment_directory",""));
            % THE IN-MEMORY COUNT FIRST, the checkpoint only when there is no
            % in-memory count to have. The runner reports each acquisition as
            % it finishes (see its ProgressFcn), so during and after a run
            % this is already known and reading the file would only confirm
            % it. A resumed run is the case that has a checkpoint and no
            % in-memory history, and that is exactly when the fallback is
            % correct rather than merely cheaper.
            if isfield(controller.RunProgress,"completed_in_batch")
                inBatch=double(controller.RunProgress.completed_in_batch);
            else
                if isempty(trials), trials=controller.currentBatchTrials(); end
                inBatch=completed_in_trials(trials);
            end
            progress.completed_acquisitions=min( ...
                max(completedBefore,0)+inBatch,progress.total_acquisitions);
        end

        function progress=progressSnapshot(controller)
            %PROGRESSSNAPSHOT The small run-observability payload, on its own.
            %   What ProgressChangedFcn hands its observer, and what a
            %   frontend renders while a Run request is still outstanding.
            %   Deliberately runProgress() plus the lifecycle word and
            %   nothing else: no cells, no plan summary, no manifest walk, no
            %   disk. See ProgressChangedFcn.
            progress=controller.runProgress();
            progress.lifecycle=controller.lifecycle();
            progress.revision=controller.Revision;
        end

        function paths=startNewRun(controller,outputRoot)
            %STARTNEWRUN Freeze current editable state as the active run.
            arguments
                controller
                outputRoot (1,1) string = ""
            end
            previousFolder=controller.ActiveRunFolder;
            paths=controller.freezeRun(outputRoot);
            if strlength(previousFolder)>0
                controller.setStatus(["Froze a new run and made it active:"; ...
                    controller.ActiveRunFolder; ...
                    "The previous run remains on disk and can be continued "+ ...
                    "with Resume run…:";previousFolder]);
            end
        end

        function paths=startNewBatch(controller,outputRoot,options)
            %STARTNEWBATCH Reuse one completed frozen definition in a new batch.
            arguments
                controller
                outputRoot (1,1) string = ""
                options.Automatic (1,1) logical = false
            end
            if isempty(controller.ActiveRunPlan) || ...
                    strlength(controller.ActiveRunFolder)==0
                error("adaptive_optopatch:FrozenRunRequired", ...
                    "Freeze or resume a run before starting a new batch.");
            end
            if ~options.Automatic
                controller.assertNotRunning("Starting a new batch");
            end
            if ~batch_is_complete(controller.currentBatchTrials())
                error("adaptive_optopatch:CompletedBatchRequired", ...
                    "Start new batch is available only after the current batch completes.");
            end
            sourcePlan=controller.ActiveRunPlan;
            sourceFolder=controller.ActiveRunFolder;
            sourceBatch=batch_identity(sourcePlan,sourceFolder);
            plan=reresolve_batch_schedule(sourcePlan);
            plan.manifest=reset_execution_state(plan.manifest);
            if strlength(outputRoot)==0
                outputRoot=string(fileparts(char(sourceFolder)));
            end
            [plan,paths]=controller.saveExecutionBatch( ...
                plan,outputRoot,double(sourceBatch.batch_number)+1,sourceBatch);
            % The same experiment definition, so the same inputs: a fresh
            % batch of an unchanged plan is still a plan that matches what
            % the operator configured, and Run must stay available.
            if isfield(sourcePlan,"execution_inputs")
                plan.execution_inputs=sourcePlan.execution_inputs;
            end
            controller.ActiveRunPlan=plan;
            controller.ActiveRunFolder=paths.output_directory;
            controller.LastRun=struct([]);
            controller.EditableStateChanged=false;
            controller.LifecycleState="FROZEN";
            controller.setStatus(["Fresh execution batch ready:"; ...
                controller.ActiveRunFolder; ...
                "Same experiment definition with a fresh randomized schedule."; ...
                "Previous completed batch preserved at:";sourceFolder]);
        end

        function value=startNewBatchEnabled(controller,trials)
            arguments
                controller
                % Passed in by legalActions when getState has already read them.
                trials = []
            end
            value=false;
            if isempty(controller.ActiveRunPlan) || ...
                    strlength(controller.ActiveRunFolder)==0 || ...
                    controller.LifecycleState=="RUNNING"
                return
            end
            if isempty(trials), trials=controller.currentBatchTrials(); end
            value=batch_is_complete(trials);
        end

        function returnToEditing(controller)
            controller.assertNotRunning("Returning to editing");
            controller.ActiveRunPlan=struct([]);
            controller.ActiveRunFolder="";
            controller.LastRun=struct([]);
            controller.LifecycleState="EDITABLE";
            controller.EditableStateChanged=false;
            controller.setStatus( ...
                "Returned to editing. Frozen run artifacts remain on disk.");
        end

        function value=returnToEditingEnabled(controller)
            value=~isempty(controller.ActiveRunPlan) && ...
                strlength(controller.ActiveRunFolder)>0 && ...
                controller.LifecycleState~="RUNNING";
        end

        function plan=resumeRun(controller,folder)
            arguments
                controller
                folder (1,1) string
            end
            controller.assertNotRunning("Resuming a run");
            reference=load_required(folder,"reference_model.mat","reference");
            targets=load_required(folder,"pattern_bundle.mat","targets");
            manifest=load_required(folder,"trial_manifest.mat","manifest");
            session=load_required(folder,"planning_session.mat","planning_session");
            [~,resolvedProtocols]=load_frozen_protocol_archive( ...
                fullfile(folder,"pulse_protocol.mat"));
            definition=adaptive_optopatch.load_protocol( ...
                fullfile(folder,"protocol_definition.mat"));
            fovState=load_required(folder,"fov_state.mat","fov_state");
            plan=struct("schema_version","1.0.0","built_at","frozen", ...
                "reference",reference,"targets",targets, ...
                "protocol_definition",definition,"protocol",definition, ...
                "resolved_protocols",{resolvedProtocols}, ...
                "fov_state",fovState,"manifest",manifest,"session",session, ...
                "advisories",manifest_advisories(manifest));
            plan.execution_batch=batch_identity(plan,folder);
            % A resumed run is the active plan by the operator's choice,
            % the same claim the cleared EditableStateChanged flag has
            % always made. Adopting the current inputs makes it READY
            % rather than permanently out of date; any edit after this
            % stales it like any other plan.
            plan.execution_inputs=controller.executionInputs();
            controller.ActiveRunPlan=plan;
            controller.ActiveRunFolder=folder;
            controller.LastRun=struct([]);
            controller.EditableStateChanged=false;
            controller.LifecycleState="FROZEN";
            controller.setStatus(["Loaded frozen run for resume. " ...
                "Editable controls were not substituted into it."]);
        end

        function run=runNext(controller)
            run=controller.executePlan(1);
        end

        function run=runAll(controller)
            run=controller.executeRepeatedBatches();
        end

        function stopAfterCurrent(controller)
            %STOPAFTERCURRENT Ask the active runner to stop after this trial.
            controller.StopRequested=true;
            controller.bumpRevision();
            % Acknowledged on the progress channel, because the operator
            % pressed this DURING a run and the reply to their action is
            % queued behind it. This is what turns the button into
            % "Stop requested" rather than leaving it looking unpressed.
            controller.notifyProgressChanged();
        end

        function trials=currentBatchTrials(controller)
            %CURRENTBATCHTRIALS Frozen trials updated by this batch's checkpoint.
            trials=table;
            if isempty(controller.ActiveRunPlan), return; end
            trials=controller.ActiveRunPlan.manifest.trials;
            checkpoint=batch_checkpoint_path(controller.ActiveRunFolder,trials);
            if strlength(checkpoint)==0 || ~isfile(checkpoint), return; end
            saved=load(checkpoint,"run");
            if isfield(saved,"run") && isfield(saved.run,"trials") && ...
                    height(saved.run.trials)==height(trials)
                trials=saved.run.trials;
            end
        end

        function root=defaultRunRoot(controller)
            root=controller.RunRoot;
            if strlength(root)==0 && isfield(controller.ReferenceInfo,"snapshot_directory")
                root=string(controller.ReferenceInfo.snapshot_directory);
            end
            if strlength(root)==0, root=string(pwd); end
        end

        function value=currentObisPowerW(controller)
            value=NaN;
            if isempty(controller.LuminosApp), return; end
            try
                laser=controller.LuminosApp.getDevice("Laser_Device","name","488", ...
                    "displayWarning",false);
                if ~isempty(laser), value=double(laser.SetPower); end
            catch
            end
        end
    end

    methods (Access=private)
        function noteRoiTransferEdit(controller,cellId,kind)
            % Per-cell edits after a transfer, so the saved FOV says which
            % somata are exactly the carried-over geometry and which not.
            if isempty(controller.RoiTransfer), return; end
            edits=controller.RoiTransfer.cell_edits;
            edits(end+1,1)=struct("cell_id",string(cellId),"kind",string(kind), ...
                "at",string(datetime("now"),"yyyy-MM-dd'T'HH:mm:ss"));
            controller.RoiTransfer.cell_edits=edits;
            map=controller.RoiTransfer.id_map;
            row=find([map.current_cell_id]==string(cellId),1);
            if ~isempty(row)
                if kind=="deleted"
                    map(row).state="excluded_by_operator";
                    map(row).current_cell_id="";
                else
                    map(row).edited=true;
                end
                controller.RoiTransfer.id_map=map;
            end
            controller.RoiTransfer.candidate_pairs= ...
                adaptive_optopatch.resolve_transferred_pairs( ...
                controller.RoiTransfer.candidate_pairs,map);
        end

        function noteSomaEditedAfterImport(controller)
            % Imported somata changed by hand here: the run will no longer
            % match the saved segmentation exactly, and says so.
            if ~isempty(controller.SegmentationSource)
                controller.SegmentationSource.edited_in_ao=true;
            end
        end

        function summary=segmentationSummary(controller)
            % What getState reports about an imported segmentation; never
            % the label image itself.
            source=controller.SegmentationSource;
            summary=struct("imported",false,"path","","modified_at","", ...
                "imported_at","","cell_count",0,"edited_in_ao",false, ...
                "dropped_piece_labels",zeros(1,0));
            if isempty(source), return; end
            summary.imported=true;
            summary.path=source.path;
            summary.modified_at=source.modified_at;
            summary.imported_at=source.imported_at;
            summary.cell_count=numel(source.cell_labels);
            summary.edited_in_ao=source.edited_in_ao;
            if ~isempty(source.dropped_pieces)
                summary.dropped_piece_labels=[source.dropped_pieces.label];
            end
        end

        function image=snapshotPixelsAsSaved(controller)
            % The snap's img with its saved class - what a segmentation's
            % image hash was computed from (ReferenceImage is a single copy).
            info=controller.ReferenceInfo;
            try
                image=info.metadata.voltage_camera.raw_archive.img;
            catch
                error("adaptive_optopatch:NoSegmentation", ...
                    "The loaded reference does not carry its snapshot's pixels; reload the snapshot.");
            end
        end

        function bumpRevision(controller)
            controller.Revision=controller.Revision+1;
            controller.notifyStateChanged();
        end

        function notifyStateChanged(controller)
            %NOTIFYSTATECHANGED Tell an attached view to redraw, revision as is.
            %   Separate from bumpRevision because a rolled-back commit has
            %   to do exactly one of the two: the MATLAB planning window
            %   must redraw, because it painted the intermediate state, but
            %   the revision must NOT advance - getState() is byte-for-byte
            %   what it was before the attempt, and Revision means "what
            %   getState() would return has changed".
            if isa(controller.StateChangedFcn,"function_handle")
                controller.StateChangedFcn();
            end
        end

        function notifyProgressChanged(controller)
            %NOTIFYPROGRESSCHANGED Tell a progress observer where the run is.
            %   Separate from notifyStateChanged, and never called instead of
            %   it: the two have different audiences and carry different
            %   amounts. See ProgressChangedFcn.
            %
            %   A broken observer must not abort an acquisition, so this
            %   cannot throw into the runner that called it.
            if ~isa(controller.ProgressChangedFcn,"function_handle"), return; end
            try
                controller.ProgressChangedFcn(controller.progressSnapshot());
            catch observerError
                warning("adaptive_optopatch:ProgressObserverFailed", ...
                    "An Adaptive Optopatch progress observer failed and was " + ...
                    "ignored: %s",observerError.message);
            end
        end

        function applyRunnerProgress(controller,record)
            %APPLYRUNNERPROGRESS Adopt one acquisition boundary from the runner.
            %   The runner's ProgressFcn lands here. It updates the in-memory
            %   RunProgress and tells the progress observer - and does NOT
            %   bump the revision.
            %
            %   NOT A REVISION BUMP, deliberately. Revision means "what
            %   getState() would return has changed", and a frontend uses it
            %   to decide whether to re-base its uncommitted draft. Advancing
            %   it once per acquisition would make every draft in every
            %   browser look stale for the length of a run, and would make
            %   the operator's own stop_after_current arrive against a
            %   revision that had moved since they pressed it. Progress is
            %   observability, not committed experiment state; it travels on
            %   its own channel.
            arguments
                controller
                record (1,1) struct
            end
            if isempty(controller.RunProgress), return; end
            progress=controller.RunProgress;
            if isfield(record,"completed_in_batch")
                progress.completed_in_batch=double(record.completed_in_batch);
            end
            if isfield(record,"trial_index")
                progress.current_acquisition=double(record.trial_index);
            end
            if isfield(record,"trial_id")
                progress.current_trial_id=double(record.trial_id);
            end
            if isfield(record,"status")
                progress.current_status=string(record.status);
            end
            if isfield(record,"experiment_directory") && ...
                    strlength(string(record.experiment_directory))>0
                progress.experiment_directory=string(record.experiment_directory);
            end
            controller.RunProgress=progress;
            controller.notifyProgressChanged();
        end

        function point=captureCommitPoint(controller)
            %CAPTURECOMMITPOINT Everything applyPlanDraft may change, saved.
            %   The committed configuration this operation writes, plus the
            %   prepared-plan fields freezeRun replaces. Deliberately a
            %   NAMED LIST rather than a copy of the object: the reference
            %   image, the soma geometry and the loaded protocol are not
            %   touched by a draft commit, and copying them would make this
            %   expensive for no benefit.
            point=struct( ...
                "CellState",controller.CellState, ...
                "PlanParameters",controller.PlanParameters, ...
                "ActiveRunPlan",controller.ActiveRunPlan, ...
                "ActiveRunFolder",controller.ActiveRunFolder, ...
                "LastRun",controller.LastRun, ...
                "RunProgress",controller.RunProgress, ...
                "EditableStateChanged",controller.EditableStateChanged, ...
                "LifecycleState",controller.LifecycleState, ...
                "Status",controller.Status, ...
                "Revision",controller.Revision);
        end

        function restoreCommitPoint(controller,point)
            %RESTORECOMMITPOINT Put the committed state back, revision included.
            %   The revision goes back too, and that is the point rather
            %   than an oversight. A caller whose draft was refused must be
            %   able to fix it and try again; if the failed attempt had
            %   advanced the revision, the retry would be refused as stale
            %   for a change the controller never kept. Restoring it is
            %   also simply correct: Revision means "what getState() would
            %   return has changed", and after a rollback it has not.
            controller.CellState=point.CellState;
            controller.PlanParameters=point.PlanParameters;
            controller.ActiveRunPlan=point.ActiveRunPlan;
            controller.ActiveRunFolder=point.ActiveRunFolder;
            controller.LastRun=point.LastRun;
            controller.RunProgress=point.RunProgress;
            controller.EditableStateChanged=point.EditableStateChanged;
            controller.LifecycleState=point.LifecycleState;
            controller.Status=point.Status;
            controller.Revision=point.Revision;
            % A view that painted the intermediate state has to be told to
            % paint this one; the revision stays where it was.
            controller.notifyStateChanged();
        end

        function invalidateCellSummary(controller)
            controller.CellSummaryCache=[];
        end

        function assertNotRunning(controller,action)
            %ASSERTNOTRUNNING Refuse mutations that would corrupt a live run.
            %   The backend enforces this rather than relying on disabled
            %   widgets, so any frontend gets the same protection.
            if controller.LifecycleState=="RUNNING"
                error("adaptive_optopatch:AcquisitionActive", ...
                    "%s is unavailable while an acquisition is active.",action);
            end
        end

        function device=orangeDmdDevice(controller)
            %ORANGEDMDDEVICE The recording DMD, resolved the way a run does.
            profile=controller.OnePhotonProfile;
            if ~isfield(profile,"orange_dmd")
                error("adaptive_optopatch:OrangeDmdNotDeclared", ...
                    "The active rig profile declares no Orange DMD.");
            end
            device=controller.LuminosApp.getDevice("DMD", ...
                "name",profile.orange_dmd.name,"displayWarning",false);
            if numel(device)~=1
                error("adaptive_optopatch:RequiredDeviceMissing", ...
                    "Expected one Luminos DMD named '%s', found %d.", ...
                    profile.orange_dmd.name,numel(device));
            end
        end

        function releaseRecordingMaskDevice(controller,ownership)
            %RELEASERECORDINGMASKDEVICE Blank the preview and give the DMD back.
            %   Blank BEFORE release, for the reason restore_1p_hardware
            %   releases last: releasing restores the device's Write Stack
            %   setting, and a generic stack could reload over the blank if
            %   anything armed an acquisition in between.
            %
            %   Neither step may throw. This runs from error paths and from
            %   every invalidation hook, and a DMD that refuses to blank
            %   must not stop the claim being released or replace the
            %   exception already propagating.
            try
                device=controller.orangeDmdDevice();
                device.Target=adaptive_optopatch.blank_dmd_pattern(device);
                device.Write_Static();
            catch
            end
            try
                adaptive_optopatch.release_dmd_pattern_ownership(ownership);
            catch
            end
        end

        function markEditableChanged(controller,options)
            arguments
                controller
                % Whether this edit changes WHAT WOULD BE RECORDED. Almost
                % every editable change does - a target selection, a soma
                % edit, a spatial parameter, a loaded protocol - and a
                % projected mask that outlived the geometry it was drawn
                % from would be showing the operator the wrong cells while
                % they chose an illumination level for them.
                %
                % The Orange recording voltage is the exception, and the
                % reason this is a flag rather than an unconditional
                % clear: it is a level AO applies during an acquisition
                % and changes no geometry, so taking the mask down when
                % the operator types it in would remove the mask at
                % exactly the moment it is being used to choose that number.
                options.InvalidatesRecordingMask (1,1) logical = true
            end
            % Cleared rather than redrawn: AO does not put light on the
            % preparation that nobody just asked for.
            if options.InvalidatesRecordingMask
                controller.clearRecordingMask();
            end
            % A frozen run (or one loaded via resumeRun) is authoritative
            % once it exists and is never mutated or discarded here:
            % editable edits made afterward apply only to a future run.
            if controller.LifecycleState=="RUNNING", return; end
            controller.EditableStateChanged=true;
            if strlength(controller.ActiveRunFolder)==0
                controller.ActiveRunPlan=struct([]);
                controller.LifecycleState="EDITABLE";
            end
        end

        function clearFovOwnedState(controller)
            %CLEARFOVOWNEDSTATE Forget everything that belongs to this FOV.
            %   THE DEFINITION OF FOV-OWNED STATE, in one place, because
            %   three operations replace the field of view and all three
            %   must mean the same thing by it:
            %
            %     startNewFov      leaves it cleared: no reference at all
            %     adoptReference   installs a camera snapshot afterwards
            %     setFovState      installs a saved FOV's cells afterwards
            %
            %   Before this existed the first two of those were separate
            %   inline sequences and the third a longer one, which is how
            %   the prepared plan came to survive a reference change in one
            %   path and not the other. What is cleared, and why:
            %
            %     the reference       image, metadata and the provenance
            %                         that says which chooser entry is
            %                         loaded. The caller sets the last two
            %                         again if it is installing something.
            %     the geometry        canonical polygons, stable cell ids
            %                         and the next index. Vertices are
            %                         indices into a particular frame.
            %     the cell state      every per-cell decision, Blue
            %                         calibration, note and QC record. They
            %                         are keyed by cell_id, and cell ids are
            %                         local to a FOV.
            %     the cached masks    CellSummaryCache, which rasterises
            %                         those polygons over that image.
            %     the prepared plan   ActiveRunPlan and ActiveRunFolder, and
            %                         with them the resolved schedule, the
            %                         target bundle, the preflight result
            %                         and the batch identity, all of which
            %                         name cells that no longer exist.
            %     the run record      LastRun and RunProgress, which describe
            %                         acquisitions of the old field.
            %
            %   THE PREPARED PLAN IS DISCARDED, unlike after an ordinary
            %   edit. markEditableChanged deliberately keeps a frozen plan
            %   alive when one has been archived, because an edit made after
            %   freezing applies to a FUTURE run and the archived one is
            %   still a true description of something. Replacing the field
            %   of view is not that: the plan's targets are somata that are
            %   gone, so it is not a description of anything this session
            %   can still do. Nothing is deleted from disk - the archived
            %   bundle stays exactly where updatePlan wrote it - and what is
            %   dropped is only the controller's live association with it.
            %
            %   Run is refused afterwards either way: planStatus already saw
            %   the reference group go stale. What clearing adds is that the
            %   session stops REPORTING a run and a plan belonging to a field
            %   of view it no longer has.
            %
            %   DOES NOT BUMP THE REVISION and does not set a status line:
            %   each caller does exactly one of each, so a FOV replacement
            %   is one externally visible transition rather than a cascade.
            %   Callers guarantee not-RUNNING before reaching here.
            % Before the cells it was drawn from are forgotten. A recording
            % mask projected for the old field of view is not a preview of
            % anything this session can still do.
            controller.clearRecordingMask();
            controller.ReferenceImage=[];
            controller.ReferenceInfo=struct([]);
            controller.ReferenceSourceKind="";
            controller.ReferenceSourcePath="";
            controller.SegmentationSource=struct([]);
            controller.RoiTransfer=struct([]);
            controller.FovGeometry=adaptive_optopatch.create_fov_geometry();
            controller.CellState=struct([]);
            controller.invalidateCellSummary();
            controller.ActiveRunPlan=struct([]);
            controller.ActiveRunFolder="";
            controller.LastRun=struct([]);
            controller.RunProgress=struct([]);
            controller.LifecycleState="EDITABLE";
            controller.EditableStateChanged=true;
            % Last, so that the new identity names the cleared state and
            % never a half-replaced one.
            controller.advanceReferenceIdentity();
        end

        function advanceReferenceIdentity(controller)
            %ADVANCEREFERENCEIDENTITY Declare that this is a DIFFERENT reference.
            %   THE ONE PLACE fov.reference_revision moves, and therefore the
            %   definition of reference identity for everything downstream:
            %   two states carry the same reference exactly when they carry
            %   the same reference_revision.
            %
            %   Reached from clearFovOwnedState and from nowhere else, so
            %   the three operations that replace the field of view -
            %   adoptReference for a camera snapshot, setFovState for a saved
            %   Adaptive Optopatch FOV, startNewFov for no FOV at all - each
            %   advance it exactly once. Those are the only ways the pixels
            %   under the somata are replaced, and each of them replaces the
            %   cells with them, so every cell_id in the new state names a
            %   different biological cell from the one it named before - or,
            %   after startNewFov, no cell at all. That is the fact consumers
            %   need: a frontend holding
            %   uncommitted per-cell decisions must discard them, a frontend
            %   displaying pixels must stop treating them as this reference's,
            %   and an interaction in progress must be abandoned.
            %
            %   It is deliberately NOT bumped by an edit within one FOV -
            %   drawing, moving or deleting a soma, a decision, a plan
            %   parameter, or a run. Those advance Revision alone, and a
            %   frontend re-bases its draft on them rather than discarding it.
            %
            %   Monotonic, so an identity is never reused within a session.
            controller.ReferenceRevision=controller.ReferenceRevision+1;
        end

        function adoptReference(controller,image,info)
            %ADOPTREFERENCE Install a camera snapshot as the session's FOV.
            %   The old field of view is forgotten through the shared
            %   primitive - see clearFovOwnedState, which is also what an
            %   explicit New FOV does and is the whole of why the two
            %   transitions cannot come to mean different things - and the
            %   new pixels are installed on top of the cleared state.
            %
            %   ReferenceSourceKind and ReferenceSourcePath are left empty
            %   by the clear and set afterwards by whatever installed this
            %   reference: a stale provenance would have the chooser mark
            %   the wrong entry as the loaded one.
            controller.clearFovOwnedState();
            controller.ReferenceImage=image;
            controller.ReferenceInfo=info;
            controller.FovGeometry=adaptive_optopatch.create_fov_geometry( ...
                double(size(image,1:2)));
            controller.bumpRevision();
        end

        function matchSimulatedReferenceCamera(controller,referenceCamera)
            % Real Luminos camera state is owned by Luminos and never changed here.
            if isa(controller.LuminosApp, ...
                    "adaptive_optopatch.testing.SimulatedLuminosApp")
                controller.LuminosApp.matchReferenceCameraGeometry(referenceCamera);
            end
        end

        function applyFovPlanParameters(controller,fovState,reference)
            %APPLYFOVPLANPARAMETERS Restate the planning values a FOV owns.
            %   The parameters below belong to a particular field of view -
            %   a saved bundle records what it was planned with, and
            %   loading it restates them. Everything else in
            %   default_plan_parameters is session- or rig-level and is
            %   left alone: the scanner motion limits, the two override
            %   permissions, and Repeats.
            %
            %   THAT SPLIT IS PART OF THE FRONTEND CONTRACT. A frontend
            %   holding uncommitted plan-parameter edits has to discard
            %   exactly the ones named here when the reference changes,
            %   because the new FOV has just stated its own values for
            %   them; keeping an override would silently countermand the
            %   bundle. The React side lists the same names in
            %   planDraft.ts as FOV_SCOPED_PLAN_PARAMETERS. Nothing
            %   enforces the correspondence across the language boundary,
            %   so change the two together.
            parameters=controller.PlanParameters;
            if isfield(fovState,"stimulation_mode") && ...
                    ismember(string(fovState.stimulation_mode),["1p_dmd","2p_spiral"])
                parameters.stimulation_mode=string(fovState.stimulation_mode);
            end
            parameters.microns_per_pixel=fov_number(fovState,"microns_per_pixel", ...
                reference.microns_per_pixel,parameters.microns_per_pixel);
            parameters.spiral_radius_um=fov_number(fovState,"spiral_radius_um", ...
                NaN,parameters.spiral_radius_um);
            parameters.spiral_density_points_per_volt=fov_number(fovState, ...
                "spiral_density_points_per_volt",NaN, ...
                parameters.spiral_density_points_per_volt);
            parameters.orange_expansion_pixels=fov_number(fovState, ...
                "orange_expansion_pixels",NaN,parameters.orange_expansion_pixels);
            parameters.blue_mask_adjustment_pixels=fov_number(fovState, ...
                "blue_mask_adjustment_pixels",NaN, ...
                parameters.blue_mask_adjustment_pixels);
            controller.PlanParameters=parameters;
        end

        function [folder,stem]=fovBundleIdentity(controller)
            %FOVBUNDLEIDENTITY Where a saved FOV goes, and what it is called.
            %   Both are derived from the CAMERA SNAPSHOT this FOV descends
            %   from, not from whatever file was last loaded. A FOV saved
            %   from snap_FOV001 is therefore snap_FOV002 and not
            %   snap_FOV001_FOV001: reference.source_snapshot survives a
            %   save/load round trip, so the whole chain of bundles stays
            %   named for, and grouped with, the one snapshot they all view.
            if isempty(controller.ReferenceImage)
                error("adaptive_optopatch:NothingToSave", ...
                    "Load a reference FOV before saving one.");
            end
            snapshotPath=info_string(controller.ReferenceInfo,"snapshot_path");
            folder=""; stem="";
            if strlength(snapshotPath)>0
                [folder,stem]=fileparts(snapshotPath);
                folder=string(folder); stem=string(stem);
            end
            if strlength(stem)==0
                % A reference installed directly rather than read from a
                % file - the FOV still has an identity, and it is the one
                % every artifact built from it already uses.
                stem=info_string(controller.ReferenceInfo,"snapshot_name");
            end
            if strlength(folder)==0
                roots=controller.snapshotSearchRoots();
                roots=roots(strlength(roots)>0);
                if ~isempty(roots), folder=roots(1); end
            end
        end

        function roots=snapshotSearchRoots(controller)
            %SNAPSHOTSEARCHROOTS Folders snapshotChoices() reads, in order.
            roots=controller.SnapshotRoot;
            if strlength(roots)==0
                roots=adaptive_optopatch.luminos_snapshot_root( ...
                    controller.LuminosApp);
            end
            currentPath=info_string(controller.ReferenceInfo,"snapshot_path");
            if strlength(currentPath)>0
                roots(end+1,1)=string(fileparts(currentPath));
            end
        end

        function roots=protocolSearchRoots(controller)
            %PROTOCOLSEARCHROOTS Folders protocolChoices() reads, in order.
            roots=controller.ProtocolRoot;
            if strlength(roots)==0
                roots=adaptive_optopatch.default_protocol_root();
            end
            if strlength(controller.ProtocolPath)>0
                roots(end+1,1)=string(fileparts(controller.ProtocolPath));
            end
        end

        function value=referenceImageSize(controller)
            value=[0 0];
            if ~isempty(controller.ReferenceImage)
                value=double(size(controller.ReferenceImage,1:2));
            end
        end

        function value=captureRunControls(controller,options)
            %CAPTURERUNCONTROLS The run settings a plan is frozen with.
            %   IncludeObservedPower is false for the staleness comparison.
            %   active_obis_power_w is a live device read, and
            %   executionInputs removed it from the struct on the very next
            %   line anyway - so a frontend poll was querying the 488 laser
            %   once a second to produce a number nothing then looked at.
            %   The archived session snapshot still records it.
            arguments
                controller
                options.IncludeObservedPower (1,1) logical = true
            end
            parameters=controller.PlanParameters;
            observedPower=NaN;
            if options.IncludeObservedPower
                observedPower=controller.currentObisPowerW();
            end
            value=struct("active_obis_power_w",observedPower, ...
                "repeat_batch_count",parameters.repeat_batch_count, ...
                "maximum_velocity_v_per_s",parameters.maximum_velocity_v_per_s, ...
                "maximum_acceleration_v_per_s2",parameters.maximum_acceleration_v_per_s2, ...
                "allow_calibration_extrapolation",parameters.allow_calibration_extrapolation, ...
                "allow_camera_rate_override",parameters.allow_camera_rate_override, ...
                ... % Frozen with the plan, and part of the staleness
                ... % comparison: changing the orange level changes the
                ... % recording, so a prepared plan must not be run with a
                ... % value it was not prepared against.
                "orange_recording_voltage_v",parameters.orange_recording_voltage_v);
        end

        function [plan,paths]=saveExecutionBatch( ...
                controller,plan,outputRoot,batchNumber,sourceBatch) %#ok<INUSL>
            paths=adaptive_optopatch.save_bundle(outputRoot, ...
                plan.reference,plan.targets,plan.manifest, ...
                "CreateSubfolder",true, ...
                "SubfolderPrefix","adaptive_optopatch_run", ...
                "SessionState",plan.session,"FovState",plan.fov_state);
            identity=make_batch_identity( ...
                paths.output_directory,batchNumber,sourceBatch);
            plan.manifest=attach_batch_identity(plan.manifest,identity);
            plan.session.execution_batch=identity;
            plan.execution_batch=identity;
            manifest=plan.manifest; %#ok<NASGU>
            save(paths.manifest,"manifest");
            planning_session=plan.session; %#ok<NASGU>
            save(paths.session,"planning_session","-v7.3");
            paths.protocol=fullfile(paths.output_directory,"pulse_protocol.mat");
            save_frozen_protocol_archive(paths.protocol,plan.resolved_protocols, ...
                plan.manifest.trials.trial_id);
            paths.protocol_definition=fullfile(paths.output_directory, ...
                "protocol_definition.mat");
            adaptive_optopatch.save_protocol(paths.protocol_definition, ...
                plan.protocol_definition);
        end

        function run=executeRepeatedBatches(controller)
            if isempty(controller.ActiveRunPlan) || ...
                    strlength(controller.ActiveRunFolder)==0
                controller.freezeRun();
            end
            % Read from the PREPARED plan, not from the editable field.
            % Both hold the same number inside one prepare-then-run cycle -
            % changing the field stales the plan, so it cannot be run until
            % it is prepared again - and taking it from the plan is what
            % makes the summary's repeat count and the progress total
            % describe the thing that is actually executing.
            batchCount=prepared_repeat_count(controller.ActiveRunPlan, ...
                controller.PlanParameters.repeat_batch_count);
            perRepeat=height(controller.ActiveRunPlan.manifest.trials);
            controller.enterRunningState();
            cleanup=onCleanup(@()controller.finishRunning()); %#ok<NASGU>
            for batch=1:batchCount
                % completed_in_batch starts at zero for each repeat and is
                % advanced by applyRunnerProgress as the runner reports. It
                % is seeded HERE rather than left absent so that runProgress
                % does not fall back to the previous repeat's checkpoint
                % during the gap before the first acquisition of this one.
                controller.RunProgress=struct("repeat_index",batch, ...
                    "repeat_count",batchCount, ...
                    "acquisitions_per_repeat",perRepeat, ...
                    "completed_in_batch",0, ...
                    "current_acquisition",0, ...
                    "current_trial_id",NaN, ...
                    "current_status","", ...
                    "experiment_directory","");
                controller.notifyProgressChanged();
                controller.setStatus(sprintf("Running repeat %d of %d", ...
                    batch,batchCount));
                run=controller.executePlan(0,"ManageRunState",false);
                if controller.StopRequested || ~batch_is_complete(run.trials)
                    return
                end
                controller.setStatus(sprintf("Completed repeat %d of %d", ...
                    batch,batchCount));
                if batch<batchCount
                    controller.startNewBatch("","Automatic",true);
                    controller.LifecycleState="RUNNING";
                end
            end
        end

        function run=executePlan(controller,count,options)
            % Continue an existing active frozen run whenever one exists.
            % Editable changes since freezing do not by themselves trigger a
            % new freeze here; only the absence of an active frozen run does.
            arguments
                controller
                count (1,1) double
                options.ManageRunState (1,1) logical = true
            end
            if isempty(controller.ActiveRunPlan) || ...
                    strlength(controller.ActiveRunFolder)==0
                controller.freezeRun();
            end
            plan=controller.ActiveRunPlan;
            if options.ManageRunState
                controller.enterRunningState();
                cleanup=onCleanup(@()controller.finishRunning()); %#ok<NASGU>
            end
            simulation=isa(controller.LuminosApp, ...
                "adaptive_optopatch.testing.SimulatedLuminosApp");
            outputRoot="";
            if simulation
                outputRoot=fullfile(controller.ActiveRunFolder,"simulation_runs");
            end
            frozenControls=frozen_run_controls(plan);
            scanner=struct([]);
            has2p=any(plan.manifest.trials.twophoton_event_count>0);
            if has2p
                if ~isfield(plan.reference,"scanner") || ...
                        ~isfield(plan.reference.scanner,"tform")
                    error("adaptive_optopatch:FrozenScannerCalibrationMissing", ...
                        "The frozen reference model does not contain a scanner targeting calibration.");
                end
                scanner=plan.reference.scanner;
            end
            run=adaptive_optopatch.run_mixed_manifest( ...
                plan.manifest,plan.targets,controller.LuminosApp, ...
                "ReleaseLevel","standard", ...
                "OutputDirectory",controller.ActiveRunFolder, ...
                "OutputRoot",outputRoot,"Resume",true,"StopAfterTrial",count, ...
                "ConfirmTrajectoryTest",true,"ConfirmLiveOutput",true, ...
                "LaserPowerW",frozenControls.laser_power_w, ...
                "OnePhotonProfile",profile_with_orange_voltage( ...
                    controller.OnePhotonProfile,frozenControls), ...
                "MaximumVelocityVPerS",frozenControls.maximum_velocity_v_per_s, ...
                "MaximumAccelerationVPerS2",frozenControls.maximum_acceleration_v_per_s2, ...
                "AllowCalibrationExtrapolation",frozenControls.allow_calibration_extrapolation, ...
                "AllowCameraRateOverride",frozenControls.allow_camera_rate_override, ...
                "StopRequestedFcn",@()controller.StopRequested, ...
                "ProgressFcn",@(record)controller.applyRunnerProgress(record), ...
                "ScannerCalibration",scanner);
            controller.LastRun=run;
            controller.setStatus("Run stopped normally. Frozen plan: "+ ...
                controller.ActiveRunFolder);
        end

        function enterRunningState(controller)
            controller.LifecycleState="RUNNING";
            controller.StopRequested=false;
            controller.bumpRevision();
            % The browser cannot see this through getState until the Run
            % request returns, which is the whole length of the batch, so
            % the lifecycle change is announced on the progress channel as
            % well. Without it the tab would keep showing the pre-run
            % "ready" snapshot while the rig was already acquiring.
            controller.notifyProgressChanged();
        end

        function finishRunning(controller)
            controller.StopRequested=false;
            if controller.LifecycleState=="RUNNING"
                controller.LifecycleState="FROZEN";
            end
            controller.bumpRevision();
            controller.notifyProgressChanged();
        end

        function summary=fovSummary(controller)
            % source_kind and source_path report WHICH entry of the unified
            % chooser is loaded and which kind it was, so a view can say
            % whether the cells on screen were restored from a saved FOV or
            % drawn on a fresh snapshot in this session.
            geometry=controller.FovGeometry;
            summary=struct("loaded",~isempty(controller.ReferenceImage), ...
                "fov_id","","rig_name","","camera_name","","camera_bin",NaN, ...
                "snapshot_path","","snapshot_directory","", ...
                "source_kind",controller.ReferenceSourceKind, ...
                "source_path",controller.ReferenceSourcePath, ...
                "image_size",geometry.image_size, ...
                "roi_origin_xy",[NaN NaN], ...
                "reference_revision",controller.ReferenceRevision, ...
                "cell_count",numel(geometry.polygons), ...
                "next_cell_index",geometry.next_cell_index, ...
                "image_coordinate_space","snapshot_intrinsic_pixels", ...
                "segmentation_available",false, ...
                "segmentation",controller.segmentationSummary());
            sidecar=controller.segmentationSidecarPath();
            summary.segmentation_available=strlength(sidecar)>0 && isfile(sidecar);
            info=controller.ReferenceInfo;
            if isempty(info), return; end
            summary.fov_id=info_string(info,"snapshot_name");
            summary.snapshot_path=info_string(info,"snapshot_path");
            summary.snapshot_directory=info_string(info,"snapshot_directory");
            summary.camera_name=info_string(info,"camera_name");
            if isfield(info,"camera_bin"), summary.camera_bin=double(info.camera_bin); end
            if isfield(info,"metadata") && isfield(info.metadata,"rig_name")
                summary.rig_name=string(info.metadata.rig_name);
            end
            % Where this frame sits on the sensor. Reported so a view can say
            % WHICH crop is loaded; it is not a transform anything applies -
            % canonical vertices are intrinsic to this image and stay that way.
            if isfield(info,"metadata") && ...
                    isfield(info.metadata,"voltage_camera") && ...
                    isfield(info.metadata.voltage_camera,"ROI")
                roi=double(info.metadata.voltage_camera.ROI);
                if numel(roi)>=3, summary.roi_origin_xy=[roi(1) roi(3)]; end
            end
        end

        function rows=cellRows(controller)
            summary=controller.cellSummary();
            n=numel(summary);
            rows=repmat(struct("cell_id","","recording_enabled",true, ...
                "stimulation_enabled",true,"selected_blue_voltage_v",NaN, ...
                "area_pixels",0,"centroid_xy",[NaN NaN], ...
                "edge_distance_pixels",-1,"qc_status","CHECK", ...
                "vertex_count",0),n,1);
            for k=1:n
                decisions=cell_state_for_id(controller.CellState,summary(k).cell_id);
                rows(k).cell_id=summary(k).cell_id;
                rows(k).recording_enabled=logical(decisions.recording_enabled);
                rows(k).stimulation_enabled=logical(decisions.stimulation_enabled);
                rows(k).selected_blue_voltage_v= ...
                    double(decisions.selected_blue_voltage_v);
                rows(k).area_pixels=summary(k).area_pixels;
                rows(k).centroid_xy=summary(k).centroid_xy;
                rows(k).edge_distance_pixels=summary(k).edge_distance_pixels;
                rows(k).qc_status=summary(k).qc_status;
                rows(k).vertex_count=size(controller.FovGeometry.polygons{k},1);
            end
        end

        function state=protocolState(controller)
            state=struct("loaded",~isempty(controller.Protocol), ...
                "path",controller.ProtocolPath,"summary",struct());
            if ~isempty(controller.ProtocolSummary)
                state.summary=controller.ProtocolSummary;
            end
        end

        function summary=activeRunSummary(controller,trials)
            arguments
                controller
                % Passed in by getState, which has already read them.
                trials = []
            end
            summary=struct("frozen",false,"folder",controller.ActiveRunFolder, ...
                "batch_id","","batch_number",NaN,"trial_count",0, ...
                "completed_trial_count",0,"batch_complete",false);
            if isempty(controller.ActiveRunPlan) || ...
                    strlength(controller.ActiveRunFolder)==0
                return
            end
            if isempty(trials), trials=controller.currentBatchTrials(); end
            identity=batch_identity(controller.ActiveRunPlan, ...
                controller.ActiveRunFolder);
            summary.frozen=true;
            summary.batch_id=string(identity.batch_id);
            summary.batch_number=double(identity.batch_number);
            summary.trial_count=height(trials);
            summary.completed_trial_count=sum(ismember( ...
                string(trials.acquisition_status),["completed","analyzed"]));
            summary.batch_complete=batch_is_complete(trials);
        end
    end
end

function advisories=accounting_advisories(reports)
%ACCOUNTING_ADVISORIES Unaccounted terminals, once, across every trial.
%   Under report-only these do not block, but they must not disappear
%   either: the point of this rollout is to find out what is really on the
%   VU's outputs, and the operator is who reads it.
advisories=strings(0,1);
for k=1:numel(reports)
    advisories=[advisories;reports{k}.warnings(:)]; %#ok<AGROW>
end
advisories=unique(advisories,"stable");
end

function value=prepared_repeat_count(plan,fallback)
%PREPARED_REPEAT_COUNT How many repeats one press of Run performs.
%   Taken from the plan that will execute, so the number an operator is
%   shown and the number the loop runs are the same number. A plan from
%   before repeats were archived, or one reconstructed by resume, falls back
%   to the editable value.
value=double(fallback);
if isempty(plan) || ~isfield(plan,"session") || ...
        ~isfield(plan.session,"run_controls")
    return
end
controls=plan.session.run_controls;
if isfield(controls,"repeat_batch_count") && ...
        isfinite(double(controls.repeat_batch_count))
    value=double(controls.repeat_batch_count);
end
end

function identifier=plan_refusal_identifier(status)
%PLAN_REFUSAL_IDENTIFIER Which refusal a non-ready plan is.
%   Distinct identifiers so the endpoint can classify them as lifecycle
%   refusals rather than as faults, and so a caller can tell "there is
%   nothing to run" from "what there is is out of date".
switch status
    case "running", identifier="adaptive_optopatch:AcquisitionActive";
    case "not_ready", identifier="adaptive_optopatch:PlanNotReady";
    otherwise, identifier="adaptive_optopatch:PlanUpdateRequired";
end
end

function message=plan_status_message(status,report)
%PLAN_STATUS_MESSAGE What to tell the operator about the plan, in their words.
%   No internal vocabulary: no freeze, no batch, no lifecycle. The stale
%   groups are named because "something changed" is not actionable and
%   "the somata changed" is.
switch status
    case "not_ready"
        message="Not ready. "+strjoin(report.blocking_issues," ");
    case "running"
        message="Running.";
    case "ready"
        message="Ready to run.";
    otherwise
        if ~report.prepared
            message="Press Update plan to prepare this experiment."; return
        end
        message="The plan is out of date ("+ ...
            strjoin(stale_input_labels(report.stale_inputs),", ")+ ...
            "). Press Update plan.";
end
end

function labels=stale_input_labels(names)
%STALE_INPUT_LABELS Group names as an experimenter would say them.
known=struct( ...
    "reference","the reference FOV", ...
    "somata","soma geometry", ...
    "cell_decisions","cell Record/Stim/Blue V", ...
    "protocol","the pulse protocol", ...
    "spatial","spatial settings", ...
    "run_controls","run settings");
labels=strings(0,1);
for name=reshape(string(names),1,[])
    if isfield(known,char(name))
        labels(end+1,1)=string(known.(char(name))); %#ok<AGROW>
    else
        labels(end+1,1)=name; %#ok<AGROW>
    end
end
if isempty(labels), labels="the experiment"; end
end

function set_scanner_warning(controller,value)
%SET_SCANNER_WARNING Put back the warning a read-only preview refreshed.
%   buildSpatialArtifacts re-reads the live scanner calibration and records
%   what it found. That is the right thing during planning and the wrong
%   thing during a preview: the preview reports the warning in its own
%   payload, and the state poll must not change because somebody looked.
controller.ScannerWarning=value;
end

% -----------------------------------------------------------------------
% Spatial preview
% -----------------------------------------------------------------------

function outline=mask_outline(mask,cellId,parameterName,parameterValue,decisions)
%MASK_OUTLINE One canonical mask, as the boundaries the GUI plots.
%   `decisions` is the map target_decisions built, so every outline says
%   whether its cell is Record- and Stim-enabled. The flags travel WITH the
%   geometry rather than deciding whether there is any: a view can grey a
%   deselected cell, and the operator can still see where it is.
arguments
    mask
    cellId
    parameterName
    parameterValue
    decisions struct = struct([])
end
%   bwboundaries of exactly the mask build_target_preview produced, in
%   [row column] which is [y x] in snapshot-intrinsic pixels - the same
%   conversion the MATLAB axes do when they plot p(:,2) against p(:,1).
%   Several rings are possible for one mask and all are returned; nothing
%   here closes, simplifies or smooths them.
boundaries=bwboundaries(logical(mask));
rings=cell(numel(boundaries),1);
for k=1:numel(boundaries)
    ring=boundaries{k};
    rings{k}=[ring(:,2) ring(:,1)];
end
outline=empty_outline();
outline.cell_id=string(cellId);
outline.rings=rings;
outline.pixel_count=sum(logical(mask),"all");
outline.(parameterName)=double(parameterValue);
if ~isempty(decisions)
    index=find(string({decisions.cell_id})==outline.cell_id,1);
    if ~isempty(index)
        outline.recording_enabled=logical(decisions(index).recording_enabled);
        outline.stimulation_enabled=logical(decisions(index).stimulation_enabled);
    end
end
end

function decisions=target_decisions(targets)
%TARGET_DECISIONS Each target cell's Record/Stim flags, for the outlines.
%   Read off the bundle, which records them per target, so the preview
%   reports the same decisions the execution path reads rather than a second
%   opinion about them.
decisions=struct([]);
if ~isfield(targets,"targets") || isempty(targets.targets), return; end
for k=1:numel(targets.targets)
    decisions(k).cell_id=string(targets.targets(k).cell_id);
    decisions(k).recording_enabled= ...
        logical(target_flag(targets.targets(k),"recording_enabled"));
    decisions(k).stimulation_enabled= ...
        logical(target_flag(targets.targets(k),"stimulation_enabled"));
end
end

function value=target_flag(target,name)
value=true;
if isfield(target,name) && ~isempty(target.(name))
    value=logical(target.(name));
end
end

function parameters=spatial_overrides(requested)
%SPATIAL_OVERRIDES The uncommitted spatial values a preview may draw with.
%   ONLY THE FIVE that describe geometry, and each one coerced by the same
%   rule setPlanParameter uses. A read-only preview is not a way to set a
%   parameter the write path would have refused, and it is not a way to
%   reach a parameter that is not spatial at all.
parameters=struct([]);
if isempty(requested), return; end
allowed=["microns_per_pixel","spiral_radius_um", ...
    "spiral_density_points_per_volt","orange_expansion_pixels", ...
    "blue_mask_adjustment_pixels"];
value=struct();
for name=reshape(string(fieldnames(requested)),1,[])
    if ~any(allowed==name), continue; end
    value.(name)=coerce_plan_value(name,requested.(name));
end
if ~isempty(fieldnames(value)), parameters=value; end
end

function outline=empty_outline()
% rings is assigned rather than passed to struct(): a cell value there is
% read as one struct element per cell entry, and {} would produce an empty
% struct array instead of a struct with an empty cell in it.
outline=struct("cell_id","","pixel_count",0, ...
    "adjustment_pixels",NaN,"expansion_pixels",NaN, ...
    ... % The cell's own decisions, carried WITH its geometry. A view that
    ... % wants to distinguish a selected cell styles it; it does not have
    ... % to ask for a different preview, and nothing disappears.
    "recording_enabled",true,"stimulation_enabled",true);
outline.rings={};
end

function outlines=empty_outline_array()
outlines=repmat(empty_outline(),0,1);
end

function geometry=spiral_geometry(entry)
%SPIRAL_GEOMETRY One target's 2P scan geometry, as points to draw.
%   The circle bounding the spiral, the spiral path itself, and the
%   automatic off-cell parking point with the dark transition to it - the
%   three things the MATLAB preview draws. The path comes from
%   generate_spiral_preview, which is Luminos's Fermat spiral; it is not
%   recomputed anywhere else.
geometry=empty_spiral();
geometry.cell_id=string(entry.cell_id);
geometry.center_xy=double(entry.center_xy);
geometry.radius_pixels=double(entry.radius_pixels);
geometry.density_points_per_volt=double(entry.density_points_per_volt);
geometry.parking_xy=double(entry.parking_xy);
geometry.pulse_duration_ms=double(entry.pulse_duration_ms);
geometry.cycle_metrics=entry.cycle_metrics;
if all(isfinite(geometry.center_xy)) && isfinite(geometry.radius_pixels) && ...
        geometry.radius_pixels>0 && isfinite(geometry.density_points_per_volt) && ...
        geometry.density_points_per_volt>0
    % Capped well below the function's own default: this is a path drawn
    % in a browser, and a spiral that would need fifty thousand points to
    % render is one nobody can see the turns of anyway.
    geometry.path_xy=adaptive_optopatch.generate_spiral_preview( ...
        geometry.center_xy,geometry.radius_pixels, ...
        geometry.density_points_per_volt,"MaximumDisplayPoints",2000);
end
end

function geometry=empty_spiral()
geometry=struct("cell_id","","center_xy",[NaN NaN],"radius_pixels",NaN, ...
    "density_points_per_volt",NaN,"parking_xy",[NaN NaN], ...
    "pulse_duration_ms",NaN,"path_xy",zeros(0,2), ...
    "cycle_metrics",struct("calibrated",false));
end

function geometries=empty_spiral_array()
geometries=repmat(empty_spiral(),0,1);
end

% -----------------------------------------------------------------------
% Waveform preview
% -----------------------------------------------------------------------

function channel=make_channel(name,units,values,kind)
channel=struct("name",string(name),"units",string(units), ...
    "kind",string(kind),"values",reshape(double(values),1,[]));
end

function channels=empty_channel_array()
channels=repmat(make_channel("","",[],"analog"),0,1);
end

function event=empty_waveform_event()
event=struct("cell_id","","onset_s",NaN,"offset_s",NaN, ...
    "command_voltage_v",NaN,"is_null",false,"stimulation_source","");
end

function events=empty_waveform_event_array()
events=repmat(empty_waveform_event(),0,1);
end

function summary=empty_target_summary()
summary=struct("cell_id","","event_count",0);
end

function summaries=empty_target_summary_array()
summaries=repmat(empty_target_summary(),0,1);
end

function preview=fill_2p_waveform_preview(preview,waveforms,maximumPoints)
%FILL_2P_WAVEFORM_PREVIEW Galvo and Pockels commands, decimated for a view.
%   Uniform decimation, exactly as the MATLAB preview axes do it: these are
%   dense sample vectors at the scanner rate and a plot cannot show them
%   all. The step is reported so a view can say what it is drawing.
rate=double(waveforms.sample_rate_hz);
n=numel(waveforms.x_v);
step=max(1,ceil(n/maximumPoints));
index=1:step:n;
preview.sample_rate_hz=rate;
preview.duration_s=double(waveforms.actual_acquisition_duration_s);
preview.decimation_step=step;
preview.time_s=(index-1)/rate;
preview.window_s=[0 preview.duration_s];
preview.channels=[ ...
    make_channel("Galvo X","V",waveforms.x_v(index),"analog")
    make_channel("Galvo Y","V",waveforms.y_v(index),"analog")
    make_channel("Pockels","V",waveforms.pockels_v(index),"analog")];
% The illuminated windows, from the same per-pulse record the waveform was
% built from, so an event boundary lands exactly where the command changes.
for k=1:numel(waveforms.per_pulse)
    pulse=waveforms.per_pulse(k);
    event=empty_waveform_event();
    event.onset_s=double(pulse.on_sample)/rate;
    event.offset_s=double(pulse.off_sample)/rate;
    event.stimulation_source="2p_spiral";
    preview.events(end+1,1)=event;
end
end

function preview=fill_1p_waveform_preview(preview,plan,maximumPoints)
%FILL_1P_WAVEFORM_PREVIEW The mod488 step trace and the events behind it.
%   The first resolved acquisition of the frozen-shape plan, flattened by
%   flatten_pulse_schedule - which is where a resolved event's concrete
%   command voltage comes from - and rendered as the same rising/falling
%   edge trace the MATLAB preview plots.
resolved=plan.manifest.trials.pulse_schedule{1};
preview.acquisition_id=string(resolved.acquisition_id);
preview.duration_s=double(resolved.acquisition_duration_s);
pulses=adaptive_optopatch.flatten_pulse_schedule(resolved);

% Four edge samples per pulse. A long round robin would ask a browser to
% draw more than it usefully can, so the trace is cut at a whole pulse and
% the window it covers is reported rather than the pulses being thinned,
% which would show a schedule that was never scheduled.
maximumPulses=max(1,floor(maximumPoints/4));
if height(pulses)>maximumPulses
    pulses=pulses(1:maximumPulses,:);
    preview.truncated=true;
end
preview.window_s=[0 max(double(pulses.offset_s(end)),0)];
if ~preview.truncated, preview.window_s=[0 preview.duration_s]; end

onset=double(pulses.onset_s); offset=double(pulses.offset_s);
command=double(pulses.modulator_voltage);
zero=zeros(height(pulses),1);
preview.time_s=reshape([onset onset offset offset]',1,[]);
preview.channels=make_channel("mod488","V", ...
    reshape([zero command command zero]',1,[]),"analog");
preview.sample_rate_hz=NaN;

isNull=logical(pulses.is_null);
cellIds=string(pulses.target_cell_id);
for k=1:height(pulses)
    event=empty_waveform_event();
    event.cell_id=cellIds(k);
    event.onset_s=onset(k);
    event.offset_s=offset(k);
    event.command_voltage_v=command(k);
    event.is_null=isNull(k);
    event.stimulation_source=string(pulses.stimulation_source(k));
    preview.events(end+1,1)=event;
end

for id=reshape(unique(cellIds(~isNull),"stable"),1,[])
    summary=empty_target_summary();
    summary.cell_id=id;
    summary.event_count=sum(cellIds==id & ~isNull);
    preview.targets(end+1,1)=summary;
end
end

function preview=add_1p_channels_to_dense_preview(preview,protocol,targets,holdPattern)
% Add 1P commands on the exact dense 2P preview timebase.
pulses=adaptive_optopatch.flatten_pulse_schedule(protocol);
pulses=pulses(pulses.stimulation_source=="1p_dmd",:);
t=double(preview.time_s(:));
mod488=adaptive_optopatch.luminos_event_waveform(t, ...
    pulses.onset_s,pulses.offset_s,pulses.command_voltage_v,0)';
for k=1:height(pulses)
    event=empty_waveform_event();
    event.cell_id=string(pulses.target_cell_id(k));
    event.onset_s=double(pulses.onset_s(k));
    event.offset_s=double(pulses.offset_s(k));
    event.command_voltage_v=double(pulses.command_voltage_v(k));
    event.stimulation_source="1p_dmd";
    preview.events(end+1,1)=event;
end
plan=adaptive_optopatch.build_dmd_sequence_plan(protocol,targets, ...
    "HoldPatternUntilTrigger",holdPattern);
width=max(3/double(preview.sample_rate_hz),20e-6);
triggerOnset=double(plan.dmd_trigger_s(:));
advance=adaptive_optopatch.luminos_event_waveform(t,triggerOnset, ...
    triggerOnset+width,ones(size(triggerOnset)),0)';
preview.channels(end+1)=make_channel("mod488","V",mod488,"analog");
preview.channels(end+1)=make_channel("Blue DMD advance","logical",advance,"digital");
end

function tf=rig_has_two_photon_path(profile)
%RIG_HAS_TWO_PHOTON_PATH Whether this rig can deliver 2p_spiral stimulation.
%   The same rule preflight and the runners apply: the Spinning Upright
%   declares no scanner or 2P modulator.
tf=string(profile.rig_name)~="Spinning_Upright";
end

function parameters=default_plan_parameters()
%DEFAULT_PLAN_PARAMETERS Canonical editable planning values.
%   These are the values the GUI controls used to hold literally. Blue
%   command voltage is deliberately absent: it is resolved from the
%   protocol, acquisition, event, or per-cell calibration.
parameters=struct( ...
    "stimulation_mode","2p_spiral", ...
    "microns_per_pixel",0.35, ...
    "spiral_radius_um",6, ...
    "spiral_density_points_per_volt",10, ...
    "orange_expansion_pixels",2, ...
    "blue_mask_adjustment_pixels",-1, ...
    "screen_repeats",1, ...
    "pulse_count",200, ...
    "pulse_duration_ms",5, ...
    "dark_interval_min_ms",45, ...
    "dark_interval_max_ms",55, ...
    "pre_delay_ms",100, ...
    "post_delay_ms",100, ...
    "maximum_velocity_v_per_s",1000, ...
    "maximum_acceleration_v_per_s2",6e6, ...
    "allow_calibration_extrapolation",false, ...
    "allow_camera_rate_override",false, ...
    ... % 594 nm recording illumination, in VOLTS on the rig's own
    ... % modulator command - not mW and not mW/mm2, because nothing here
    ... % applies an absolute calibration and a unit that implies one would
    ... % be a lie. NaN until somebody chooses it: AO drives mod594 during
    ... % its acquisitions and has no business inventing an illumination
    ... % level, so the plan stays not_ready until it is set.
    "orange_recording_voltage_v",NaN, ...
    "repeat_batch_count",1);
end

function name=plan_parameter_name(name)
%PLAN_PARAMETER_NAME Resolve an accepted alias to its canonical field.
name=lower(string(name));
aliases=struct("mode","stimulation_mode", ...
    "dmd_erosion_pixels","blue_mask_adjustment_pixels", ...
    "maximum_velocity","maximum_velocity_v_per_s", ...
    "maximum_acceleration","maximum_acceleration_v_per_s2");
if isfield(aliases,char(name)), name=string(aliases.(char(name))); end
if ~isfield(default_plan_parameters(),char(name))
    error("adaptive_optopatch:UnknownPlanParameter", ...
        "Unknown editable plan parameter: %s",name);
end
end

function value=coerce_plan_value(name,value)
switch name
    case "stimulation_mode"
        value=string(value);
        if ~ismember(value,["1p_dmd","2p_spiral"])
            error("adaptive_optopatch:UnknownStimulationMode", ...
                "Stimulation mode must be 1p_dmd or 2p_spiral.");
        end
    case {"allow_calibration_extrapolation","allow_camera_rate_override"}
        value=logical(value);
    case "orange_recording_voltage_v"
        % The one plan parameter whose unset state is meaningful, so NaN
        % is accepted here and refused by planBlockingIssues instead -
        % which is what lets the interface show an empty field rather
        % than a number nobody chose. The range is the rig's, read from
        % the live profile by orange_recording_voltage at build time.
        value=double(value);
        if ~isscalar(value)
            error("adaptive_optopatch:InvalidPlanParameter", ...
                "%s must be a scalar voltage.",name);
        end
    otherwise
        value=double(value);
        if ~isscalar(value) || ~isfinite(value)
            error("adaptive_optopatch:InvalidPlanParameter", ...
                "%s must be a finite scalar.",name);
        end
end
end

function voltage=validate_blue_voltage(value)
if isnumeric(value) && isscalar(value) && isreal(value)
    voltage=double(value);
elseif (ischar(value) || isstring(value)) && isscalar(string(value))
    voltage=str2double(string(value));
else
    voltage=NaN;
end
if ~isfinite(voltage) || voltage<=0 || voltage>5
    error("adaptive_optopatch:InvalidCellCalibration", ...
        "Blue V (1P) must be a finite number in (0,5] V.");
end
end

function tf=known_and_present(choices,choiceId)
%KNOWN_AND_PRESENT Whether a cached choice still names a file on disk.
index=find([choices.choice_id]==choiceId,1);
tf=~isempty(index) && isfile(choices(index).path);
end

function value=next_index_after(cellIds)
numbers=zeros(numel(cellIds),1);
for k=1:numel(cellIds)
    token=regexp(char(cellIds(k)),'^cell_(\d+)$','tokens','once');
    if ~isempty(token), numbers(k)=str2double(token{1}); end
end
value=max([numbers;0])+1;
end

function info=reference_info_from_model(reference)
metadata=struct("rig_name",reference.rig_name, ...
    "voltage_camera",reference.voltage_camera);
if isfield(reference,"stimulation_dmd")
    metadata.stimulation_dmd=reference.stimulation_dmd;
end
if isfield(reference,"scanner"), metadata.scanner=reference.scanner; end
sourceSnapshot="";
if isfield(reference,"source_snapshot")
    sourceSnapshot=string(reference.source_snapshot);
end
sourceExperiment="";
if isfield(reference,"source_experiment")
    sourceExperiment=string(reference.source_experiment);
end
cameraName="Camera 1";
if isfield(reference.voltage_camera,"name")
    cameraName=string(reference.voltage_camera.name);
end
cameraBin=1;
if isfield(reference.voltage_camera,"bin")
    cameraBin=double(reference.voltage_camera.bin);
end
info=struct("metadata",metadata,"snapshot_path",sourceSnapshot, ...
    "snapshot_directory",sourceExperiment, ...
    "snapshot_name",string(reference.fov_id), ...
    "image_size",reference.image_size, ...
    "camera_name",cameraName,"camera_bin",cameraBin,"timestamp",[]);
end

function value=info_string(info,name)
value="";
if isfield(info,name), value=string(info.(name)); end
end

function fovState=apply_blue_voltage(fovState,cellId,voltage)
%APPLY_BLUE_VOLTAGE Store a per-cell Blue voltage, preserving its provenance.
%   Exactly what setCellBlueVoltage does to one cell, factored out so the
%   single-cell action and the draft commit cannot drift apart about what a
%   stored voltage carries with it: the existing notes and acquisition are
%   read forward, and the calibration snapshot is NOT replaced, because a
%   typed-in number was not measured.
notes=""; acquisition="";
ids=string({fovState.cells.cell_id}); index=find(ids==cellId,1);
if ~isempty(index)
    if isfield(fovState.cells,"calibration_notes")
        notes=string(fovState.cells(index).calibration_notes);
    end
    if isfield(fovState.cells,"calibration_acquisition")
        acquisition=string(fovState.cells(index).calibration_acquisition);
    end
end
fovState=adaptive_optopatch.update_cell_calibration(fovState,cellId, ...
    "CommandVoltageV",voltage,"Notes",notes, ...
    "Acquisition",acquisition,"ReplaceCalibrationSnapshot",false);
end

function value=batch_value(edit,name)
%BATCH_VALUE An optional numeric field of one batch edit, or [] for absent.
value=[];
if ~isfield(edit,name) || isempty(edit.(name)), return; end
value=edit.(name);
end

function value=batch_flag(edit,name)
%BATCH_FLAG One eligibility decision out of a batched edit, or "unchanged".
%   Empty means the field was not sent, which update_cell_eligibility reads
%   as "leave that decision alone" - the same convention the single-cell
%   form uses, so a batch cannot do anything a sequence of single edits
%   could not.
value=[];
if ~isfield(edit,name) || isempty(edit.(name)), return; end
value=logical(edit.(name));
end

function value=fov_number(fovState,name,preferredFallback,currentFallback)
value=currentFallback;
if isfinite(preferredFallback), value=double(preferredFallback); end
if isfield(fovState,name) && isscalar(fovState.(name)) && ...
        isfinite(double(fovState.(name)))
    value=double(fovState.(name));
end
end

function cellState=cell_state_for_id(fovState,cellId)
cellState=struct("recording_enabled",true,"stimulation_enabled",true, ...
    "selected_blue_voltage_v",NaN);
if isempty(fovState) || ~isfield(fovState,"cells"), return; end
ids=string({fovState.cells.cell_id}); index=find(ids==cellId,1);
if isempty(index), return; end
for name=string(fieldnames(cellState))'
    if isfield(fovState.cells,name), cellState.(name)=fovState.cells(index).(name); end
end
end

function fovState=merge_cell_state(fovState,previous)
fovState.reference=merge_reference_cell_state(fovState.reference,previous);
fovState.cells=fovState.reference.cells;
end

function reference=merge_reference_cell_state(reference,previous)
if isempty(previous) || ~isfield(previous,"cells"), return; end
oldIds=string({previous.cells.cell_id});
stateFields=["recording_enabled","stimulation_enabled", ...
    "selected_blue_voltage_v", ...
    "calibration_notes","calibration_acquisition", ...
    "blue_calibration","blue_calibration_history"];
for k=1:numel(reference.cells)
    index=find(oldIds==string(reference.cells(k).cell_id),1);
    if isempty(index), continue; end
    for name=stateFields
        if isfield(previous.cells,name)
            reference.cells(k).(name)=previous.cells(index).(name);
        end
    end
end
end

function polygons=masks_to_polygons(masks)
polygons=cell(size(masks,3),1);
for k=1:size(masks,3)
    boundaries=bwboundaries(logical(masks(:,:,k)));
    if isempty(boundaries), polygons{k}=zeros(0,2); continue; end
    [~,index]=max(cellfun(@(p)size(p,1),boundaries));
    boundary=boundaries{index};
    polygons{k}=[boundary(:,2) boundary(:,1)];
end
end

function [calibration,warningMessage]=persisted_scanner_calibration()
calibration=struct([]); warningMessage="";
try
    [artifact,status]=adaptive_optopatch.get_active_galvo_calibration();
    if ~status.found, return; end
    validation=adaptive_optopatch.validate_galvo_calibration_artifact(artifact);
    if ~validation.passed
        warningMessage="Persisted calibration was rejected: "+ ...
            strjoin(validation.issues,"; ");
        return
    end
    profile=adaptive_optopatch.virtual_upright_2p_profile();
    calibration=struct("name",artifact.scanner_name, ...
        "device_type","Scanning_Device", ...
        "tform",artifact.calibration.tform, ...
        "sample_rate",profile.scanner.sample_rate_hz, ...
        "source","active_galvo_calibration", ...
        "calibration_id",artifact.calibration_id, ...
        "transform_direction","galvo_volts_to_camera_pixels");
catch exception
    warningMessage="Could not load persisted scanner calibration: "+ ...
        string(exception.message);
end
end

function protocol=protocol_with_effective_voltage(protocol,isNull)
protocol=adaptive_optopatch.normalize_protocol(protocol);
if isNull, protocol.events.command_voltage_v(:)=0; end
end

function controls=frozen_run_controls(plan)
saved=plan.session.run_controls;
controls=struct;
% Luminos/React owns the OBIS setpoint. NaN tells the runner to preserve
% it; the observed value remains archived in the plan.
controls.laser_power_w=NaN;
% Command voltages are resolved per event and frozen into the manifest;
% there is no run-level voltage control to restore.
controls.maximum_velocity_v_per_s=saved.maximum_velocity_v_per_s;
controls.maximum_acceleration_v_per_s2=saved.maximum_acceleration_v_per_s2;
controls.allow_calibration_extrapolation=saved.allow_calibration_extrapolation;
controls.allow_camera_rate_override=saved.allow_camera_rate_override;
% The orange recording level this plan was frozen with. A bundle written
% before AO owned mod594 carries none, and NaN is the honest answer there:
% orange_recording_voltage refuses it by name, which is a better outcome
% than re-running an old plan at a level nobody chose for it.
controls.orange_recording_voltage_v=NaN;
if isfield(saved,"orange_recording_voltage_v")
    controls.orange_recording_voltage_v= ...
        double(saved.orange_recording_voltage_v);
end
% How many repeats one press of Run performs. Archived with the plan so the
% summary and the progress count describe the plan rather than whatever the
% editable field says now; a bundle written before this carried it reports
% one repeat, which is what running it once has always meant.
controls.repeat_batch_count=1;
if isfield(saved,"repeat_batch_count")
    controls.repeat_batch_count=double(saved.repeat_batch_count);
end
end

function profile=profile_with_orange_voltage(profile,parameters)
%PROFILE_WITH_ORANGE_VOLTAGE The rig profile carrying this plan's orange level.
%   The Orange recording voltage is an experimental choice, so it lives in
%   the plan parameters and is frozen with the run - but every consumer of
%   it reads the rig PROFILE, which is also what declares the modulator's
%   name, port and range and what is already archived with each acquisition.
%   Injecting it here keeps one reader (orange_recording_voltage) and makes
%   the archived profile say what was actually driven.
if ~isfield(profile,"orange_modulator"), return; end
if ~isfield(parameters,"orange_recording_voltage_v"), return; end
profile.orange_modulator.recording_v= ...
    double(parameters.orange_recording_voltage_v);
end

function rate=planned_sample_rate_hz(profile,hardware)
%PLANNED_SAMPLE_RATE_HZ The rate this acquisition WILL be quantised at.
%   A rig AO owns the timing of uses the profile's rate; one that still
%   inherits uses whatever the Waveforms tab is on, which is what its
%   resolver already validated.
if isfield(profile.daq,"sample_rate_hz")
    rate=double(profile.daq.sample_rate_hz);
    return
end
rate=double(hardware.daq.global_props.rate);
end

function period=planned_frame_period_s(profile,camera)
%PLANNED_FRAME_PERIOD_S The frame period this acquisition WILL run at.
%   On a rig whose profile declares the cadence, AO sets it at arming time,
%   so the period a blanket state table must lock to is the declared one -
%   not whatever the Camera tab happens to be showing while the plan is
%   being updated. Rigs that still inherit their cadence read the live
%   camera, exactly as before.
cadence=adaptive_optopatch.camera_cadence_for_profile(profile);
if cadence.declared
    period=cadence.frame_period_ms/1000;
    return
end
period=adaptive_optopatch.daq_camera_frame_period_s(camera);
end

function preflight_camera_frames(cameras,durationS,allowOverride,onlyCameraIndex)
original=arrayfun(@(camera)double(camera.frames_requested),cameras);
cleanup=onCleanup(@()restore_camera_frames(cameras,original)); %#ok<NASGU>
adaptive_optopatch.set_camera_frames_for_duration(cameras,durationS, ...
    "AllowRateLimitOverride",allowOverride, ...
    "OnlyCameraIndex",onlyCameraIndex);
end

function restore_camera_frames(cameras,frames)
for k=1:numel(cameras), cameras(k).frames_requested=frames(k); end
end

function value=load_required(folder,filename,variable)
path=fullfile(folder,filename);
if ~isfile(path)
    error("adaptive_optopatch:IncompleteFrozenRun", ...
        "Frozen run is missing %s.",filename);
end
saved=load(path,variable);
if ~isfield(saved,variable)
    error("adaptive_optopatch:IncompleteFrozenRun", ...
        "%s does not contain %s.",filename,variable);
end
value=saved.(variable);
end

function value=manifest_advisories(manifest)
value=struct([]);
if isfield(manifest,"advisories"), value=manifest.advisories; end
end

function identity=make_batch_identity(folder,batchNumber,source)
[~,batchId]=fileparts(char(folder));
if isempty(source)
    frozenDefinitionId=string(batchId);
    frozenDefinitionDirectory=string(folder);
    rerunOfBatchId="";
    rerunOfBatchDirectory="";
else
    frozenDefinitionId=string(source.frozen_definition_id);
    frozenDefinitionDirectory=string(source.frozen_definition_directory);
    rerunOfBatchId=string(source.batch_id);
    rerunOfBatchDirectory=string(source.batch_directory);
end
identity=struct("schema_version","1.0.0", ...
    "batch_id",string(batchId),"batch_number",double(batchNumber), ...
    "batch_directory",string(folder), ...
    "frozen_definition_id",frozenDefinitionId, ...
    "frozen_definition_directory",frozenDefinitionDirectory, ...
    "rerun_of_batch_id",rerunOfBatchId, ...
    "rerun_of_batch_directory",rerunOfBatchDirectory, ...
    "created_at",string(datetime("now","TimeZone","local")), ...
    "randomized_schedule_reused",false);
end

function identity=batch_identity(plan,folder)
if isfield(plan,"execution_batch") && ~isempty(plan.execution_batch)
    identity=plan.execution_batch;
elseif isfield(plan,"manifest") && isfield(plan.manifest,"execution_batch")
    identity=plan.manifest.execution_batch;
elseif isfield(plan,"session") && isfield(plan.session,"execution_batch")
    identity=plan.session.execution_batch;
else
    % Compatibility for frozen runs created before execution-batch metadata.
    identity=make_batch_identity(folder,1,struct([]));
end
end

function manifest=attach_batch_identity(manifest,identity)
manifest.execution_batch=identity;
n=height(manifest.trials);
manifest.trials.batch_id=repmat(identity.batch_id,n,1);
manifest.trials.batch_number=repmat(identity.batch_number,n,1);
manifest.trials.frozen_definition_id= ...
    repmat(identity.frozen_definition_id,n,1);
manifest.trials.rerun_of_batch_id=repmat(identity.rerun_of_batch_id,n,1);
end

function manifest=reset_execution_state(manifest)
n=height(manifest.trials);
manifest.trials.acquisition_status(:)="planned";
for name=["experiment_directory","analysis_status","error_message"]
    if ismember(name,string(manifest.trials.Properties.VariableNames))
        manifest.trials.(name)=repmat("",n,1);
    end
end
for name=["preflight_report","target_configuration","orange_configuration", ...
        "settings_snapshot","waveform_summary","executed_pulse_schedule"]
    if ismember(name,string(manifest.trials.Properties.VariableNames))
        manifest.trials.(name)=cell(n,1);
    end
end
end

function plan=reresolve_batch_schedule(plan)
defaults=frozen_gui_defaults(plan);
resolved=adaptive_optopatch.resolve_protocol(plan.protocol_definition, ...
    plan.fov_state,plan.targets,defaults, ...
    "FreshRandomization",true);
if numel(resolved)~=height(plan.manifest.trials)
    error("adaptive_optopatch:FrozenPlanMismatch", ...
        "Re-resolving the frozen definition changed the acquisition count.");
end
plan.resolved_protocols=resolved;
for k=1:numel(resolved)
    schedule=resolved{k};
    events=schedule.events;
    used=unique(events.target_cell_id(~events.is_null),"stable");
    if isscalar(used) && ~adaptive_optopatch.is_simultaneous_protocol(schedule)
        plan.manifest.trials.target_cell_id(k)=used;
        plan.manifest.trials.target_index(k)= ...
            events.target_index(find(~events.is_null,1));
    else
        plan.manifest.trials.target_cell_id(k)="multiple";
        plan.manifest.trials.target_index(k)=NaN;
    end
    plan.manifest.trials.pulse_schedule{k}=schedule;
    plan.manifest.trials.acquisition_duration_s(k)= ...
        schedule.acquisition_duration_s;
end
end

function defaults=frozen_gui_defaults(plan)
firstSchedule=plan.resolved_protocols{1};
firstEvent=firstSchedule.events(1,:);
parameters=plan.session.parameters;
defaults=struct( ...
    "command_voltage_v",NaN, ...
    "pulse_duration_s",double(firstEvent.duration_s), ...
    "blue_mask_adjustment_pixels",double(parameters.blue_mask_adjustment_pixels), ...
    "orange_expansion_pixels",double(parameters.orange_expansion_pixels), ...
    "spiral_radius_um",double(parameters.spiral_radius_um), ...
    "spiral_density_points_per_volt", ...
        double(parameters.spiral_density_points_per_volt));
end

function path=batch_checkpoint_path(folder,trials)
%BATCH_CHECKPOINT_PATH Where the runner that executes these trials checkpoints.
%   Routed by manifest_execution_route, which is the same decision
%   run_mixed_manifest makes when it picks a runner. Deriving it here a second
%   way is what made progress read 0/N forever for any manifest containing a
%   null control or a mix of modalities; see that function for the whole story.
path="";
if strlength(folder)==0 || isempty(trials), return; end
route=adaptive_optopatch.manifest_execution_route(trials);
if strlength(route.checkpoint_file)==0, return; end
path=fullfile(folder,route.checkpoint_file);
end

function value=batch_is_complete(trials)
value=~isempty(trials) && all(ismember( ...
    string(trials.acquisition_status),["completed","analyzed"]));
end

function value=completed_in_trials(trials)
%COMPLETED_IN_TRIALS How many acquisitions of this batch are done, from a table.
value=0;
if isempty(trials) || height(trials)==0, return; end
value=sum(ismember(string(trials.acquisition_status),["completed","analyzed"]));
end

function value=run_progress_field(progress,name,default)
%RUN_PROGRESS_FIELD One optional field of RunProgress, or a default.
%   The repeat loop creates RunProgress before the runner has reported
%   anything, so the per-acquisition half of it is absent until the first
%   report lands. Absent means "not known yet", not zero-as-a-measurement.
value=default;
if isfield(progress,name) && ~isempty(progress.(name))
    value=progress.(name);
end
end

function save_frozen_protocol_archive(path,protocols,trialIds)
if isscalar(protocols)
    assert_resolved_protocol(protocols{1},1);
    adaptive_optopatch.save_protocol(path,protocols{1});
    return
end
for k=1:numel(protocols)
    protocols{k}=assert_resolved_protocol(protocols{k},k);
end
protocol_set=struct("schema_version","1.0.0", ...
    "archive_type","resolved_acquisition_protocol_set", ...
    "acquisition_count",numel(protocols),"trial_id",trialIds(:), ...
    "protocols",{protocols(:)});
save(path,"protocol_set","-v7.3");
end

function protocol=assert_resolved_protocol(protocol,index)
report=adaptive_optopatch.validate_protocol(protocol);
if report.passed
    unresolved=~report.protocol.events.is_null & ...
        strlength(report.protocol.events.target_cell_id)==0;
    if any(unresolved)
        report.issues(end+1)="Every non-null pulse must have a resolved target cell.";
        report.passed=false;
    end
end
if ~report.passed
    error("adaptive_optopatch:UnresolvedFrozenProtocol", ...
        "Acquisition %d is not fully resolved: %s",index,strjoin(report.issues," "));
end
protocol=report.protocol;
end

function [protocol,protocols]=load_frozen_protocol_archive(path)
saved=load(path);
if isfield(saved,"protocol")
    protocol=adaptive_optopatch.load_protocol(path);
    protocols={protocol};
elseif isfield(saved,"protocol_set") && ...
        string(saved.protocol_set.archive_type)=="resolved_acquisition_protocol_set"
    protocols=saved.protocol_set.protocols;
    protocol=protocols{1};
else
    error("adaptive_optopatch:InvalidFrozenProtocolArchive", ...
        "Frozen pulse_protocol.mat has no resolved protocol archive.");
end
end

function transform=plan_targeting_transform(plan)
% The transform this plan will be executed with once frozen, so preview
% draws the trajectory the galvos will actually follow.
transform=[];
if isfield(plan,"reference") && isfield(plan.reference,"scanner") && ...
        isfield(plan.reference.scanner,"tform")
    transform=plan.reference.scanner.tform;
end
end

function value=ternary(condition,yes,no)
if condition, value=yes; else, value=no; end
end
