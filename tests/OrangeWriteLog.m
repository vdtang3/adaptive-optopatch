classdef OrangeWriteLog < handle
%ORANGEWRITELOG Ordered record of imperative writes a test listens to.
    properties
        entries (1,:) string = strings(1,0)
    end
    methods
        function add(log,event)
            log.entries(end+1)=string(event);
        end
    end
end
