function settings=rig_local_settings(rigName)
%RIG_LOCAL_SETTINGS Commissioning measurements kept on one rig's PC.
%   settings=RIG_LOCAL_SETTINGS(rigName) returns the struct stored under
%   rigName in config/rig_settings.local.json, or an empty struct when the
%   file or the rig's entry does not exist.
%
%   These are facts about one physical microscope that only a measurement on
%   it can establish - the fastest the camera line clock can drive the DAQ,
%   the tallest camera ROI shown to take every trigger. They are not code,
%   so they are not committed (AGENTS.md: machine-specific configuration
%   stays out of git); config/rig_settings.example.json is the template.
%   Nothing here has a default. A consumer that needs a missing value
%   refuses the plan and says which measurement to make.
%
%   ADAPTIVE_OPTOPATCH_RIG_SETTINGS, when set, names another file. Tests use
%   it; a rig never needs to.
arguments
    rigName (1,1) string
end
settings=struct;
path=string(getenv("ADAPTIVE_OPTOPATCH_RIG_SETTINGS"));
if strlength(path)==0
    root=fileparts(fileparts(mfilename("fullpath")));
    path=fullfile(root,"config","rig_settings.local.json");
end
if ~isfile(path), return; end
try
    decoded=jsondecode(fileread(path));
catch exception
    error("adaptive_optopatch:InvalidRigSettings", ...
        "%s is not valid JSON (%s). Fix or remove it; see " + ...
        "config/rig_settings.example.json.",path,exception.message);
end
field=matlab.lang.makeValidName(rigName);
if ~isstruct(decoded) || ~isfield(decoded,field), return; end
settings=decoded.(field);
settings.source_file=path;
end
