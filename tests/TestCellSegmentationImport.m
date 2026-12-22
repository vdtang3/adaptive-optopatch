classdef TestCellSegmentationImport < matlab.unittest.TestCase
    %TESTCELLSEGMENTATIONIMPORT Luminos Cell Segmentation files -> AO somata.
    %   The segmentation file (<stem>_segmentation.mat beside a snap) is the
    %   whole interface between the Luminos Cell Segmentation tab and AO.
    %   Owned here: the file is checked against the loaded snapshot's
    %   pixels; each label becomes one soma polygon that rasterises back to
    %   exactly its pixels, with cell_<label> as its id; importing replaces
    %   every soma and per-cell decision; the run archive carries the exact
    %   masks; the file never appears as a snapshot; and AO without any
    %   segmentation works as before.

    properties
        Folder
        Controller
    end

    methods (TestMethodSetup)
        function session(testCase)
            testCase.Folder=string(tempname);
            mkdir(testCase.Folder);
            testCase.addTeardown(@()rmdir(testCase.Folder,"s"));
            % 128 x 160 snap whose pixels are all different.
            snap=struct; %#ok<NASGU>
            snap.img=uint16(reshape(mod(1:128*160,4096),128,160));
            snap.name="Orca Fusion";
            snap.bin=1;
            snap.ref2d=imref2d(size(snap.img),[0 160],[0 128]);
            snap.timestamp=datetime("now");
            snap.tform=struct("name","DMD_Blue","tform",affine2d());
            save(fullfile(testCase.Folder,"120000full_cam-OrcaFusion.mat"),"snap");
            controller=adaptive_optopatch.AdaptiveOptopatchController( ...
                "LuminosApp",simulatedLuminosApp());
            controller.setPlanParameter("orange_recording_voltage_v", ...
                AoFixtures.orangeRecordingVoltage());
            testCase.addTeardown(@()delete(controller));
            controller.SnapshotRoot=testCase.Folder;
            controller.loadSnapshotChoice("120000full_cam-OrcaFusion");
            testCase.Controller=controller;
        end
    end

    methods (Test)
        function hashIsTheSharedDefinition(testCase)
            % Same vectors as Luminos's copy and Python hashlib.
            testCase.verifyEqual(adaptive_optopatch.cell_segmentation_image_hash( ...
                uint16(reshape(1:6,2,3))), ...
                "c0e4f59a0f6da460ae3d78769d77cc4b6d65f5073269687cf1c46595a7b8301c");
            testCase.verifyEqual(adaptive_optopatch.cell_segmentation_image_hash( ...
                reshape([0.5 1 -2 3.25 4 5],3,2)), ...
                "23bb8f5cad98ecc8a0522cdaf4a5b0b0134e25ecc8206a235b3c79799ea29484");
        end

        function labelsBecomeExactPolygonsWithTheirIds(testCase)
            labels=testCase.labels();
            testCase.writeSegmentation(labels);
            controller=testCase.Controller;
            testCase.verifyTrue(controller.getState().fov.segmentation_available);
            adaptive_optopatch.apply_controller_action(controller,"import_segmentation", ...
                struct(),controller.Revision);
            state=controller.getState();
            testCase.verifyEqual(state.fov.cell_count,3);
            testCase.verifyEqual(controller.FovGeometry.cell_ids,["cell_002";"cell_005";"cell_009"], ...
                "A cell keeps its segmentation number as its id.");
            masks=controller.somaMasks();
            for k=1:3
                value=[2 5 9];
                testCase.verifyEqual(masks(:,:,k),labels==value(k), ...
                    sprintf("Cell %d must rasterise to exactly its labelled pixels.",value(k)));
            end
            testCase.verifyTrue(state.fov.segmentation.imported);
            testCase.verifyFalse(state.fov.segmentation.edited_in_ao);
        end

        function importReplacesSomataAndTheirDecisions(testCase)
            controller=testCase.Controller;
            controller.addSomaPolygon([30 30; 46 30; 46 46; 30 46]);
            controller.addSomaPolygon([80 60; 96 60; 96 76; 80 76]);
            controller.setCellBlueVoltage("cell_002",1.4);
            controller.setCellEligibility("cell_002","StimulationEnabled",false);
            labels=zeros(128,160);
            labels(10:20,10:20)=1;
            labels(40:50,40:50)=2;
            testCase.writeSegmentation(labels);
            controller.importSegmentation();
            rows=controller.getState().cells;
            testCase.verifyEqual(numel(rows),2);
            second=rows(string({rows.cell_id})=="cell_002");
            testCase.verifyTrue(second.stimulation_enabled, ...
                "An imported cell_002 is not the cell the old decisions were about.");
            testCase.verifyTrue(isnan(second.selected_blue_voltage_v));
        end

        function piecesAndHolesAreReported(testCase)
            labels=zeros(128,160);
            labels(10:20,10:20)=1;
            labels(15,15)=0;                        % a hole: filled
            labels(60:62,100:102)=1;                % a second piece: dropped
            testCase.writeSegmentation(labels);
            report=testCase.Controller.importSegmentation();
            testCase.verifyEqual(report.dropped.label,1);
            testCase.verifyEqual(report.dropped.pixels_dropped,9);
            mask=testCase.Controller.somaMasks();
            expected=false(128,160);
            expected(10:20,10:20)=true;
            testCase.verifyEqual(mask(:,:,1),expected);
            testCase.verifySubstring(char(testCase.Controller.getState().status), 'several pieces');
        end

        function segmentationOfOtherPixelsIsRefused(testCase)
            labels=testCase.labels();
            testCase.writeSegmentation(labels,"ImageHash",repmat('0',1,64));
            testCase.verifyError(@()testCase.Controller.importSegmentation(), ...
                "adaptive_optopatch:SegmentationWrongSnapshot");
            testCase.writeSegmentation(labels(1:end-1,:));
            testCase.verifyError(@()testCase.Controller.importSegmentation(), ...
                "adaptive_optopatch:SegmentationSizeMismatch");
            testCase.verifyEqual(testCase.Controller.getState().fov.cell_count,0, ...
                "A refused import changes nothing.");
        end

        function withoutASegmentationNothingChanges(testCase)
            controller=testCase.Controller;
            testCase.verifyFalse(controller.getState().fov.segmentation_available);
            response=adaptive_optopatch.apply_controller_action(controller, ...
                "import_segmentation",struct(),controller.Revision);
            testCase.verifyFalse(response.ok);
            testCase.verifySubstring(char(response.message),'Save one from the Cell Segmentation tab');
            % Manual drawing is untouched by any of this.
            controller.addSomaPolygon([30 30; 46 30; 46 46; 30 46]);
            testCase.verifyEqual(controller.getState().fov.cell_count,1);
            testCase.verifyFalse(controller.getState().fov.segmentation.imported);
        end

        function reloadingAfterAnEditReplacesAgain(testCase)
            controller=testCase.Controller;
            labels=testCase.labels();
            testCase.writeSegmentation(labels);
            controller.importSegmentation();
            controller.deleteCell("cell_005");
            testCase.verifyTrue(controller.getState().fov.segmentation.edited_in_ao);
            labels(labels==9)=0;
            labels(100:110,130:140)=12;
            testCase.writeSegmentation(labels);
            controller.importSegmentation();
            testCase.verifyEqual(controller.FovGeometry.cell_ids,["cell_002";"cell_005";"cell_012"]);
            testCase.verifyFalse(controller.getState().fov.segmentation.edited_in_ao);
        end

        function theArchiveCarriesTheExactMasks(testCase)
            controller=testCase.Controller;
            labels=testCase.labels();
            testCase.writeSegmentation(labels);
            controller.importSegmentation();
            reference=controller.buildSpatialArtifacts();
            testCase.verifyEqual(double(reference.source_segmentation.label_image),labels);
            testCase.verifyEqual(reference.source_segmentation.cell_labels,[2 5 9]);
            session=controller.buildSessionState();
            testCase.verifyEqual(session.source_segmentation.path, ...
                string(fullfile(testCase.Folder,"120000full_cam-OrcaFusion_segmentation.mat")));
            % A new field of view forgets it.
            controller.startNewFov();
            testCase.verifyEmpty(controller.SegmentationSource);
        end

        function theFileIsNotOfferedAsASnapshot(testCase)
            testCase.writeSegmentation(testCase.labels());
            choices=testCase.Controller.snapshotChoices();
            testCase.verifyEqual([choices.choice_id],"120000full_cam-OrcaFusion");
        end
    end

    methods
        function labels=labels(~)
            % Three cells with gaps in their numbering, asymmetric shapes.
            labels=zeros(128,160);
            labels(10:20,30:45)=2;
            labels(60:75,100:104)=5;
            [x,y]=meshgrid(1:160,1:128);
            labels((x-120).^2+(y-30).^2<=36)=9;
        end

        function writeSegmentation(testCase,labels,options)
            % The file as Luminos's create_cell_segmentation writes it.
            arguments
                testCase
                labels
                options.ImageHash = ""
            end
            snap=load(fullfile(testCase.Folder,"120000full_cam-OrcaFusion.mat")).snap;
            hash=string(options.ImageHash);
            if strlength(hash)==0
                hash=adaptive_optopatch.cell_segmentation_image_hash(snap.img);
            end
            segmentation=struct("schema_version","1.0.0","kind","luminos_cell_segmentation", ...
                "snap",struct("stem","120000full_cam-OrcaFusion","image_sha256",hash, ...
                "image_size",size(snap.img)), ...
                "coordinate_space","snap_pixels", ...
                "label_image",uint16(labels),"next_label",max(labels(:))+1, ...
                "metadata",struct("created_at","2026-12-04T10:00:00", ...
                "modified_at","2026-12-04T10:05:00","methods","manual", ...
                "automatic",struct(),"notes",""));
            save(fullfile(testCase.Folder,"120000full_cam-OrcaFusion_segmentation.mat"), ...
                "segmentation");
        end
    end
end
