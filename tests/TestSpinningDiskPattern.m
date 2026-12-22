classdef TestSpinningDiskPattern < matlab.unittest.TestCase
    methods (Test)
        function recoversTwelveFrameSpatialPatternWithoutChangingMovie(testCase)
            path=string(tempname)+".bin";
            testCase.addTeardown(@()delete(path));
            fid=fopen(path,"w","ieee-le");
            for frame=1:24
                image=uint16(100*ones(3,4));
                if mod(frame-1,12)==0, image(2,3)=124; end
                fwrite(fid,image',"uint16");
            end
            fclose(fid);
            before=dir(path);
            result=adaptive_optopatch.inspect_spinning_disk_pattern( ...
                path,[3 4],16,24);
            after=dir(path);
            testCase.verifyEqual(result.period_frames,12);
            testCase.verifyEqual(result.phase_frame_count,2*ones(12,1));
            testCase.verifyGreaterThan(result.relative_phase_images(2,3,1),0);
            testCase.verifyEqual(result.relative_phase_images(1,1,1),0);
            testCase.verifyEqual(after.bytes,before.bytes);
            testCase.verifyFalse(result.corrected_movie_written);
        end

        function darkStartFramesDoNotDiluteThePattern(testCase)
            % 24 dark frames at the camera's dark offset (100 ADU, as on this
            % rig), then 24 lit frames: 200 ADU with a +24 ADU feature on
            % phase 1.
            path=string(tempname)+".bin";
            testCase.addTeardown(@()delete(path));
            fid=fopen(path,"w","ieee-le");
            for frame=1:48
                image=uint16(100*ones(3,4));
                if frame>24
                    image(:)=200;
                    if mod(frame-1,12)==0, image(2,3)=224; end
                end
                fwrite(fid,image',"uint16");
            end
            fclose(fid);
            lit=adaptive_optopatch.inspect_spinning_disk_pattern(path,[3 4],16,48, ...
                "FirstFrame",25);
            testCase.verifyEqual(lit.first_frame,25);
            testCase.verifyEqual(lit.phase_frame_count,2*ones(12,1));
            expected=224/(200+24/12)-1;
            testCase.verifyEqual(lit.relative_phase_images(2,3,1),expected,"RelTol",1e-12);
            % With the dark frames the same feature reads about a third
            % smaller: the error FirstFrame prevents.
            all=adaptive_optopatch.inspect_spinning_disk_pattern(path,[3 4],16,48);
            testCase.verifyLessThan(all.relative_phase_images(2,3,1), ...
                0.8*lit.relative_phase_images(2,3,1));
        end
    end
end
