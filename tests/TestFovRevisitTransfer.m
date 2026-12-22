classdef TestFovRevisitTransfer < matlab.unittest.TestCase
    %TESTFOVREVISITTRANSFER Manual revisit: archived somata onto a new snap.
    %   The whole operator path with no registration and no Cellpose:
    %   reference package -> today's snap -> global shift/rotation ->
    %   transferred FOV with the old IDs -> single-soma edit -> save/reload.
    %   Synthetic data only.

    properties
        Folder
        Controller
        Package
    end

    methods (TestMethodSetup)
        function session(testCase)
            testCase.Folder=string(tempname); mkdir(testCase.Folder);
            testCase.addTeardown(@()rmdir(testCase.Folder,"s"));
            testCase.Package=testCase.writePackage();
            controller=adaptive_optopatch.AdaptiveOptopatchController( ...
                "LuminosApp",simulatedLuminosApp());
            controller.setPlanParameter("orange_recording_voltage_v",AoFixtures.orangeRecordingVoltage());
            testCase.addTeardown(@()delete(controller));
            controller.SnapshotRoot=testCase.Folder;
            testCase.Controller=controller;
        end
    end

    methods (Test)
        function packageReopensWithIdsAndGrid(testCase)
            p=adaptive_optopatch.read_fov_reference_package(testCase.packageFolder());
            testCase.verifyEqual(p.cell_ids,["cell_002";"cell_005";"cell_007";"cell_011"]);
            testCase.verifyEqual(size(p.reference_image),[128 160]);
            testCase.verifyClass(p.cells,"table");
            testCase.verifyEqual(p.candidate_pairs.pre_cell_id,["cell_002";"cell_005"]);
        end

        function zeroAdjustmentKeepsGeometryAndIds(testCase)
            c=testCase.Controller;
            testCase.loadSnap(testCase.Package.reference_image,"130000a");
            r=c.transferRoisFromPackage(testCase.packageFolder());
            testCase.verifyTrue(r.grid.identical);
            testCase.verifyEqual(c.FovGeometry.cell_ids,testCase.Package.cell_ids);
            for k=1:4
                testCase.verifyEqual(c.FovGeometry.polygons{k},testCase.Package.camera_space.soma_polygons{k}, ...
                    "AbsTol",1e-9,"Zero adjustment must keep every vertex.");
            end
            s=c.cellDecisionState();
            testCase.verifyEqual([s.cells.recording_enabled]',[true;true;false;true]);
            testCase.verifyFalse(any([s.cells.stimulation_enabled]),"No Blue target unless chosen.");
            testCase.verifyEqual(c.PlanParameters.orange_expansion_pixels,30);
            testCase.verifyEqual(c.PlanParameters.blue_mask_adjustment_pixels,50);
            testCase.verifyEqual(string({r.candidate_pairs.status}),["resolved","resolved"]);
        end

        function knownCorrectionRecoversShiftedRotatedField(testCase)
            c=testCase.Controller;
            shift=[6 -4]; rot=3;
            [~,~,T]=adaptive_optopatch.transform_roi_polygons({},[128 160],"ShiftXy",shift,"RotationDeg",rot);
            moved=imwarp(testCase.Package.reference_image,affinetform2d(T),"nearest","OutputView",imref2d([128 160]));
            testCase.loadSnap(moved,"130000b");
            c.transferRoisFromPackage(testCase.packageFolder(),"ShiftXy",shift,"RotationDeg",rot);
            % The transferred soma sits on the moved blob.
            masks=c.somaMasks(); blob=moved>500;
            for k=[1 2 4]
                inside=nnz(masks(:,:,k)&blob)/nnz(masks(:,:,k));
                testCase.verifyGreaterThan(inside,0.6);
            end
            % Edit one soma; every other stays exactly where it was put.
            before=c.FovGeometry.polygons;
            c.updateSomaPolygon("cell_005",before{2}+[2 1]);
            after=c.FovGeometry.polygons;
            testCase.verifyEqual(after{2},before{2}+[2 1]);
            for k=[1 3 4], testCase.verifyEqual(after{k},before{k}); end
            m=c.RoiTransfer.id_map;
            testCase.verifyEqual([m.edited],[false true false false]);
            testCase.verifyEqual(c.RoiTransfer.cell_edits(1).cell_id,"cell_005");
        end

        function previewIsFromOriginalGeometry(testCase)
            src=testCase.Package.camera_space.soma_polygons;
            a=adaptive_optopatch.transform_roi_polygons(src,[128 160],"ShiftXy",[3 2],"RotationDeg",2);
            for i=1:50   % many intermediate previews
                adaptive_optopatch.transform_roi_polygons(src,[128 160],"ShiftXy",[i -i],"RotationDeg",i/10);
            end
            b=adaptive_optopatch.transform_roi_polygons(src,[128 160],"ShiftXy",[3 2],"RotationDeg",2);
            testCase.verifyEqual(a,b);
            % sign conventions: +x right, +y down, + rotation CCW on screen
            [p,~]=adaptive_optopatch.transform_roi_polygons({[100.5 64.5;101.5 64.5;101.5 65.5]},[128 160],"RotationDeg",90);
            testCase.verifyEqual(p{1}(1,:),[80.5 44.5],"AbsTol",1e-9, ...
                "A point right of centre goes ABOVE it for +90 deg.");
        end

        function clippedAndOffFrameCellsAreFlagged(testCase)
            c=testCase.Controller;
            testCase.loadSnap(testCase.Package.reference_image,"130000c");
            r=c.transferRoisFromPackage(testCase.packageFolder(),"ShiftXy",[-45 0]);
            st=string({r.id_map.state});
            testCase.verifyEqual(st(1),"off_frame");          % cell_002 x 20..32 -> off
            testCase.verifyEqual(st(2),"transferred_clipped");% cell_005 x 42..54 -> -3..9
            testCase.verifyFalse(any(c.FovGeometry.cell_ids=="cell_002"));
            testCase.verifyEqual(string({r.candidate_pairs.status}),["pre_missing","resolved"]);
            p=c.FovGeometry.polygons{c.FovGeometry.cell_ids=="cell_005"};
            testCase.verifyGreaterThanOrEqual(min(p(:,1)),0.5);
        end

        function excludedCandidateIsVisiblyUnresolved(testCase)
            c=testCase.Controller;
            testCase.loadSnap(testCase.Package.reference_image,"130000d");
            r=c.transferRoisFromPackage(testCase.packageFolder(),"ExcludeCellIds","cell_011", ...
                "StimulationCellIds",["cell_002" "cell_005"]);
            testCase.verifyEqual(string({r.candidate_pairs.status}),["post_missing","resolved"]);
            s=c.cellDecisionState();
            testCase.verifyEqual(string({s.cells([s.cells.stimulation_enabled]).cell_id}),["cell_002" "cell_005"]);
            c.deleteCell("cell_007");
            testCase.verifyEqual(c.RoiTransfer.id_map(3).state,"excluded_by_operator");
        end

        function replacementSnapRequiresFreshReview(testCase)
            c=testCase.Controller;
            testCase.loadSnap(testCase.Package.reference_image,"130000e");
            c.transferRoisFromPackage(testCase.packageFolder());
            testCase.loadSnap(testCase.Package.reference_image+1,"130001e");
            testCase.verifyEmpty(c.FovGeometry.polygons);
            testCase.verifyEmpty(c.RoiTransfer);
        end

        function incompatibleBinningIsRefused(testCase)
            testCase.loadSnap(testCase.Package.reference_image,"130000f",Bin=2);
            testCase.verifyError(@()testCase.Controller.transferRoisFromPackage(testCase.packageFolder()), ...
                "adaptive_optopatch:IncompatibleReferenceGeometry");
        end

        function cropOriginDifferenceIsAnExactOffset(testCase)
            c=testCase.Controller;
            img=zeros(128,160,"uint16"); img(:,1:150)=testCase.Package.reference_image(:,11:160);
            testCase.loadSnap(img,"130000g",OriginXy=[10 0]);
            r=c.transferRoisFromPackage(testCase.packageFolder());
            testCase.verifyEqual(r.grid.offset_xy,[-10 0]);
            testCase.verifyEqual(c.FovGeometry.polygons{2},testCase.Package.camera_space.soma_polygons{2}-[10 0],"AbsTol",1e-9);
        end

        function saveAndReopenKeepsEditsAndProvenance(testCase)
            c=testCase.Controller;
            testCase.loadSnap(testCase.Package.reference_image,"130000h");
            c.transferRoisFromPackage(testCase.packageFolder(),"ShiftXy",[1 2],"StimulationCellIds","cell_002");
            c.updateSomaPolygon("cell_007",c.FovGeometry.polygons{3}+[1 0]);
            polys=c.FovGeometry.polygons;
            path=c.saveNextFov();
            d=adaptive_optopatch.AdaptiveOptopatchController("LuminosApp",simulatedLuminosApp());
            testCase.addTeardown(@()delete(d));
            d.loadFov(path);
            testCase.verifyEqual(d.FovGeometry.cell_ids,testCase.Package.cell_ids);
            for k=1:4, testCase.verifyEqual(d.FovGeometry.polygons{k},polys{k},"AbsTol",1e-9); end
            t=d.RoiTransfer;
            testCase.verifyEqual(t.shift_xy,[1 2]);
            testCase.verifyEqual(t.cell_edits(1).cell_id,"cell_007");
            testCase.verifyEqual(t.mask_settings.blue_mask_adjustment_pixels,50);
            testCase.verifyEqual(d.PlanParameters.orange_expansion_pixels,30);
            s=d.cellDecisionState();
            testCase.verifyEqual(string({s.cells([s.cells.stimulation_enabled]).cell_id}),"cell_002");
            % The masks a plan is built from are the edited, reopened somata.
            [reference,~]=d.buildSpatialArtifacts();
            testCase.verifyEqual(logical(reference.roi_masks),d.somaMasks());
        end
    end

    methods
        function f=packageFolder(testCase)
            f=fullfile(testCase.Folder,"pkg");
        end

        function loadSnap(testCase,image,stem,options)
            arguments
                testCase
                image
                stem (1,1) string
                options.Bin (1,1) double = 1
                options.OriginXy (1,2) double = [0 0]
            end
            snap=struct; %#ok<NASGU>
            snap.img=uint16(image); snap.name="Orca Fusion"; snap.bin=options.Bin;
            sz=size(image);
            snap.ref2d=imref2d(sz,options.OriginXy(1)+[0 sz(2)],options.OriginXy(2)+[0 sz(1)]);
            snap.timestamp=datetime("now");
            snap.tform=struct("name","DMD_Blue","tform",affine2d());
            file=fullfile(testCase.Folder,stem+"full_cam-OrcaFusion.mat");
            save(file,"snap");
            testCase.Controller.loadSnapshot(file);
        end

        function p=writePackage(testCase)
            img=100*ones(128,160);
            centres=[26 40;48 64;90 30;120 96];   % x,y
            ids=["cell_002";"cell_005";"cell_007";"cell_011"];
            polys=cell(4,1); masks=false(128,160,4);
            [xx,yy]=meshgrid(1:160,1:128);
            for k=1:4
                h=6; c=centres(k,:);
                polys{k}=[c(1)-h c(2)-h;c(1)+h c(2)-h;c(1)+h c(2)+h;c(1)-h c(2)+h];
                masks(:,:,k)=poly2mask(polys{k}(:,1),polys{k}(:,2),128,160);
                img((xx-c(1)).^2+(yy-c(2)).^2<=36)=1000;
            end
            p=struct();
            p.schema_version='ao_fov_reference_package/1.0.0';
            p.fov_id='synthetic_fov'; p.rig_name='Virtual_Upright';
            p.camera=struct('name','Orca Fusion','serial','','serial_recorded',false, ...
                'origin_xy',[0 0],'frame_size_rows_cols',[128 160],'bin',1,'orientation','test', ...
                'microns_per_pixel',0.35,'microns_per_pixel_verified',false);
            p.reference_image=img;
            p.cell_ids=cellstr(ids);
            p.cells=struct('cell_id',{cellstr(ids)},'recording_enabled',[true;true;false;true], ...
                'stimulation_enabled',[true;true;false;false]);
            p.camera_space=struct('soma_polygons',{polys},'soma_masks',masks, ...
                'orange_combined_archived',any(masks,3),'blue_masks_archived',masks(:,:,1:2), ...
                'blue_mask_cell_ids',{cellstr(ids(1:2))});
            p.blue_targets=cellstr(ids(1:2));
            p.settings=struct('orange_expansion_pixels',30,'blue_mask_adjustment_pixels',50);
            p.candidate_pairs=struct('pre_cell_id',{{'cell_002';'cell_005'}}, ...
                'post_cell_id',{{'cell_011';'cell_007'}},'source',{{'test';'test'}});
            p.provenance=struct('acquisition_directory','synthetic');
            package=p; %#ok<NASGU>
            mkdir(testCase.packageFolder());
            save(fullfile(testCase.packageFolder(),"reference_package.mat"),"package","-v7");
            p=adaptive_optopatch.read_fov_reference_package(testCase.packageFolder());
        end
    end
end
