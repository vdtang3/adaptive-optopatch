function stamp=write_build_stamp(repositoryDirectory)
%WRITE_BUILD_STAMP Record a tree's git revision in it before it goes to a rig.
%   stamp=WRITE_BUILD_STAMP(repositoryDirectory) writes build_stamp.json into
%   repositoryDirectory (default: this Adaptive Optopatch checkout) with the
%   commit, branch, dirty state and time, read with git on THIS machine.
%   Run it where git works, then copy the tree to a rig PC that has no git:
%   software_provenance reads the stamp there. The file is gitignored here;
%   for Luminos, add build_stamp.json to its .gitignore before using it.
%   A stamp from a dirty tree says so - it does not pretend to be a commit.
arguments
    repositoryDirectory (1,1) string = string(fileparts(fileparts(mfilename("fullpath"))))
end
[status,commit]=system(sprintf('git -C "%s" rev-parse HEAD',repositoryDirectory));
if status~=0
    error("adaptive_optopatch:BuildStampNeedsGit", ...
        "git could not read %s; write the stamp on a machine with git.",repositoryDirectory);
end
[~,branch]=system(sprintf('git -C "%s" rev-parse --abbrev-ref HEAD',repositoryDirectory));
[~,changes]=system(sprintf('git -C "%s" status --porcelain',repositoryDirectory));
stamp=struct("commit",strip(string(commit)),"branch",strip(string(branch)), ...
    "working_tree_dirty",strlength(strip(string(changes)))>0, ...
    "written",string(datetime("now","TimeZone","local","Format","yyyy-MM-dd'T'HH:mm:ssZ")), ...
    "written_by","adaptive_optopatch.write_build_stamp");
fid=fopen(fullfile(repositoryDirectory,"build_stamp.json"),"w");
if fid<0
    error("adaptive_optopatch:BuildStampNotWritten","Could not write %s.", ...
        fullfile(repositoryDirectory,"build_stamp.json"));
end
fprintf(fid,"%s\n",jsonencode(stamp,"PrettyPrint",true));
fclose(fid);
end
