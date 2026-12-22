function provenance=software_provenance()
%SOFTWARE_PROVENANCE Which code built this plan: Adaptive Optopatch and Luminos.
%   provenance=SOFTWARE_PROVENANCE() keeps its original top-level fields
%   (repository, commit, working_tree_dirty, captured_at) for readers of
%   older plans, and adds what identifies the code when git cannot:
%
%     source_sha256  SHA-256 over every file in +adaptive_optopatch (path and
%                    contents), computed here and always available.
%     build_stamp    build_stamp.json in the repository root, written on a
%                    machine with git by adaptive_optopatch.write_build_stamp
%                    before the tree is copied to a rig; empty if absent.
%     luminos        the same for the Luminos tree on the path: its git
%                    commit and dirty state where git runs, and always the
%                    js_mode.json that Luminos's build.m writes (build_id and
%                    the frontend source_hash).
%
%   The 2026-11-20 Spinning Upright runs recorded commit "unknown" because
%   git was not on that PC's PATH, and nothing about Luminos at all.
packageDirectory=fileparts(mfilename("fullpath"));
repositoryDirectory=fileparts(packageDirectory);
provenance=struct("schema_version","2.0.0","repository","adaptive-optopatch", ...
    "commit","unknown","working_tree_dirty",NaN, ...
    "captured_at",string(datetime("now","TimeZone","local")));
[provenance.commit,provenance.working_tree_dirty]=git_state(repositoryDirectory);
provenance.source_sha256=tree_hash(packageDirectory);
provenance.build_stamp=read_json(fullfile(repositoryDirectory,"build_stamp.json"));

luminos=struct("root","","commit","unknown","working_tree_dirty",NaN, ...
    "js_mode",struct([]),"build_stamp",struct([]));
anchor=which("Rig_Control_App");
if ~isempty(anchor)
    root=fileparts(fileparts(anchor));      % <root>/src/Rig_Control_App.m
    luminos.root=string(root);
    [luminos.commit,luminos.working_tree_dirty]=git_state(root);
    luminos.js_mode=read_json(fullfile(root,"src","User_Interface","js_mode.json"));
    luminos.build_stamp=read_json(fullfile(root,"build_stamp.json"));
end
provenance.luminos=luminos;
end

function [commit,dirty]=git_state(folder)
commit="unknown"; dirty=NaN;
[status,out]=system(sprintf('git -C "%s" rev-parse HEAD',folder));
if status==0, commit=strip(string(out)); end
[status,out]=system(sprintf('git -C "%s" status --porcelain',folder));
if status==0, dirty=strlength(strip(string(out)))>0; end
end

function value=read_json(path)
value=struct([]);
if ~isfile(path), return; end
try
    value=jsondecode(fileread(path));
catch
    value=struct("unreadable",string(path));
end
end

function hash=tree_hash(folder)
folder=string(folder);
files=dir(fullfile(folder,"**","*"));
files=files(~[files.isdir]);
relative=strings(numel(files),1);
for k=1:numel(files)
    relative(k)=string(erase(fullfile(files(k).folder,files(k).name),folder+filesep));
end
[relative,order]=sort(strrep(relative,"\","/"));
files=files(order);
digest=java.security.MessageDigest.getInstance("SHA-256");
for k=1:numel(files)
    digest.update(uint8(char(relative(k))));
    fid=fopen(fullfile(files(k).folder,files(k).name),"r");
    if fid<0, continue; end
    bytes=fread(fid,Inf,"*uint8");
    fclose(fid);
    if ~isempty(bytes), digest.update(bytes); end
end
raw=typecast(int8(digest.digest()),"uint8");
hash=string(lower(reshape(dec2hex(raw,2)',1,[])));
end
