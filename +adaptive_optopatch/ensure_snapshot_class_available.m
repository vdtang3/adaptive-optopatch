function ensure_snapshot_class_available(snapshotPath,options)
%ENSURE_SNAPSHOT_CLASS_AVAILABLE Put CL_RefImage on the path before a snap load.
%   A Luminos Snap .mat stores snap as a CL_RefImage object. Loaded without
%   that class on the MATLAB path it does not degrade into a struct: MATLAB
%   warns and reads it as opaque uint32 data, which is useless. So when the
%   file holds a CL_RefImage and the class is missing, add Luminos's
%   Data_Structures folder from a luminos-private checkout beside
%   adaptive-optopatch, or fail saying what to add.
arguments
    snapshotPath (1,1) string
    options.InvalidFileIdentifier (1,1) string = "adaptive_optopatch:InvalidSnapshot"
end
try
    variables=whos("-file",snapshotPath);
catch cause
    % Not a readable MAT file at all: a truncated write, or something that
    % merely has the extension. That is an unusable INPUT, reported with the
    % caller's malformed-snapshot identifier rather than MATLAB's raw error.
    exception=MException(options.InvalidFileIdentifier, ...
        "Could not read %s as a MATLAB snapshot file.",snapshotPath);
    throw(addCause(exception,cause));
end
index=find(strcmp({variables.name},"snap"),1);
if isempty(index) || ~strcmp(variables(index).class,"CL_RefImage") || ...
        exist("CL_RefImage","class")~=0
    return
end

packageDirectory=fileparts(mfilename("fullpath"));
projectDirectory=fileparts(packageDirectory);
softwareDirectory=fileparts(projectDirectory);
classDirectory=fullfile(softwareDirectory,"luminos-private","src", ...
    "utils","Data_Structures");
classFile=fullfile(classDirectory,"CL_RefImage.m");
if ~isfile(classFile)
    error("adaptive_optopatch:MissingLuminosSnapshotClass", ...
        ["This MAT file stores snap as a CL_RefImage object, but MATLAB " ...
         "cannot find CL_RefImage.m. Add Luminos's " ...
         "src/utils/Data_Structures directory to the MATLAB path, then " ...
         "load the snapshot again."]);
end
addpath(classDirectory);
rehash;
end
