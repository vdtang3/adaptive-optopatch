function profile=with_rig_local_settings(profile)
%WITH_RIG_LOCAL_SETTINGS A rig profile carrying its current commissioning values.
%   profile=WITH_RIG_LOCAL_SETTINGS(profile) re-reads rig_local_settings
%   for profile.rig_name and writes the measured values into the fields the
%   profile declares for them: the line-clock bound and the camera row
%   limit. Called when the profile is built and again whenever a plan is
%   built, so editing config/rig_settings.local.json takes effect at the
%   next Update plan rather than at the next Luminos restart. A profile
%   that declares neither field is returned unchanged.
arguments
    profile (1,1) struct
end
hasClock=isfield(profile,"daq") && isfield(profile.daq,"sample_clock");
hasRows=isfield(profile,"camera") && isfield(profile.camera,"verified_maximum_rows");
if ~hasClock && ~hasRows, return; end
local=adaptive_optopatch.rig_local_settings(string(profile.rig_name));
if hasClock
    profile.daq.sample_clock.maximum_rate_hz=local_number(local,"sample_clock_maximum_rate_hz");
    profile.daq.sample_clock.maximum_rate_evidence=local_text(local,"sample_clock_evidence");
end
if hasRows
    profile.camera.verified_maximum_rows=local_number(local,"verified_maximum_camera_rows");
    profile.camera.rows_evidence=local_text(local,"camera_rows_evidence");
end
end

function value=local_number(settings,name)
value=NaN;
if isfield(settings,name) && isnumeric(settings.(name)) && isscalar(settings.(name))
    value=double(settings.(name));
end
end

function value=local_text(settings,name)
value="";
if isfield(settings,name), value=string(settings.(name)); end
if isfield(settings,"source_file") && strlength(value)>0
    value=value+" ("+string(settings.source_file)+")";
end
end
