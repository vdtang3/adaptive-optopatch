classdef TestSoftwareProvenance < matlab.unittest.TestCase
%TESTSOFTWAREPROVENANCE A plan names the code that built it, even without git.
    methods (Test)
        function recordsBothRepositoriesAndAContentHash(testCase)
            p=adaptive_optopatch.software_provenance();
            testCase.verifyEqual(p.repository,"adaptive-optopatch");
            testCase.verifyMatches(p.source_sha256,"^[0-9a-f]{64}$");
            testCase.verifyEqual(p.source_sha256, ...
                adaptive_optopatch.software_provenance().source_sha256, ...
                "The hash describes the tree, not the moment.");
            testCase.verifyTrue(isfield(p,"luminos"));
            testCase.verifyTrue(all(isfield(p.luminos, ...
                ["root","commit","working_tree_dirty","js_mode","build_stamp"])));
        end

        function aBuildStampIsReadBackWhereGitIsNotNeeded(testCase)
            folder=string(tempname); mkdir(folder);
            testCase.addTeardown(@()rmdir(folder,"s"));
            system(sprintf('git -C "%s" init -q && git -C "%s" -c user.email=t@t -c user.name=t commit -q --allow-empty -m x', ...
                folder,folder));
            stamp=adaptive_optopatch.write_build_stamp(folder);
            testCase.verifyMatches(stamp.commit,"^[0-9a-f]{40}$");
            saved=jsondecode(fileread(fullfile(folder,"build_stamp.json")));
            testCase.verifyEqual(string(saved.commit),stamp.commit);
        end
    end
end
