function issues=rig_timing_issues(profile,hardware)
%RIG_TIMING_ISSUES What stops this rig's acquisition timing from being established.
%   issues=RIG_TIMING_ISSUES(profile,hardware) returns actionable messages,
%   empty when there is nothing to fix. Preflight reports them and the
%   runner refuses to arm on any of them. Only a profile that declares a
%   dark start or a camera row limit (Spinning Upright) is checked; the
%   Virtual Upright owns its timing and returns nothing here.
%
%   1. The dark start: a DAQ rate and a clock whose seconds are known
%      (startup_dark_timing).
%   2. Trigger routing: a DAQ-triggered voltage camera takes its frame
%      triggers from a counter whose output pin (Ctr0-Ctr3 -> PFI12-PFI15 on
%      X Series) must not also be the run's start-trigger terminal. Luminos
%      refuses that at arming with NI -200022; this says so at planning.
%   3. ROI height: a DAQ-triggered voltage camera taller than the rig's
%      verified row limit (provisionally 160 rows on the Spinning Upright)
%      has been seen to skip every other trigger without reporting it.
%      Free-running cameras are not limited here: they take no triggers.
arguments
    profile (1,1) struct
    hardware (1,1) struct
end
issues=strings(0,1);
if ~isfield(profile,"startup") && ~(isfield(profile,"camera") && ...
        isfield(profile.camera,"provisional_maximum_rows"))
    return
end
props=struct([]);
if isfield(hardware,"daq") && isprop_or_field(hardware.daq,"global_props")
    props=hardware.daq.global_props;
end
if isfield(profile,"startup")
    startup=adaptive_optopatch.startup_dark_timing(profile,props);
    issues=[issues;startup.issues(:)];
end
if ~isfield(hardware,"voltage_camera") || isempty(hardware.voltage_camera)
    return
end
camera=hardware.voltage_camera;
source=upper(string(read_member(camera,"frametrigger_source","")));
if ~contains(source,"DAQ"), return; end

% 2. Trigger routing.
counter=string(read_member(camera,"trigger",""));
if strlength(counter)==0 && isfield(profile.camera,"trigger")
    counter=string(profile.camera.trigger);
end
token=regexp(char(counter),'[Cc]tr(\d)','tokens','once');
trigger="";
if isstruct(props) && isscalar(props) && isfield(props,"trigger_source")
    trigger=strip(strip(string(props.trigger_source)),"left","/");
end
if ~isempty(token) && strlength(trigger)>0
    pin="PFI"+string(12+str2double(token{1}));
    device=extractBefore(strip(counter,"left","/")+"/","/");
    if strcmpi(trigger,device+"/"+pin) || strcmpi(trigger,pin)
        issues(end+1)=sprintf(['%s is DAQ-triggered from %s, which drives ' ...
            '%s/%s, and %s is also the Waveforms protocol''s start trigger. ' ...
            'Luminos would fail to start (NI -200022). Select another trigger ' ...
            'terminal in the Waveforms tab, or run the camera free-running ' ...
            '(frame trigger Off).'],string(read_member(camera,"name","The camera")), ...
            counter,device,pin,trigger);
    end
end

% 3. ROI height.
roi=double(read_member(camera,"ROI",[NaN NaN NaN NaN]));
bin=double(read_member(camera,"bin",1));
rows=NaN;
if numel(roi)>=4, rows=roi(4)/max(bin,1); end
limit=double(profile.camera.provisional_maximum_rows);
verified=double(profile.camera.verified_maximum_rows);
basis="provisional limit of "+string(limit)+" rows (one 2026-11-25 session)";
if isfinite(verified)
    limit=verified;
    basis="verified limit of "+string(limit)+" rows ("+ ...
        string(profile.camera.rows_evidence)+")";
end
if isfinite(rows) && rows>limit
    issues(end+1)=sprintf(['%s is DAQ-triggered with a %d-row ROI, above the ' ...
        '%s. At 168-192 rows this camera has silently taken only every other ' ...
        'trigger. Reduce the ROI to %d rows, run the camera free-running, or ' ...
        'verify this height on the rig (frame spacing against VSYNC) and ' ...
        'record verified_maximum_camera_rows in config/rig_settings.local.json.'], ...
        string(read_member(camera,"name","The camera")),rows,basis,limit);
end
end

function tf=isprop_or_field(object,name)
tf=(isstruct(object) && isfield(object,name)) || (isobject(object) && isprop(object,name));
end

function value=read_member(object,name,default)
value=default;
if isstruct(object) && isfield(object,name) && ~isempty(object.(name))
    value=object.(name);
elseif isobject(object) && isprop(object,name) && ~isempty(object.(name))
    value=object.(name);
end
end
