function protocol=apply_startup_dark_schedule(protocol,startup)
%APPLY_STARTUP_DARK_SCHEDULE The one schedule an acquisition with a dark start runs.
%   protocol=APPLY_STARTUP_DARK_SCHEDULE(protocol,startup) puts
%   startup.dark_samples of darkness in front of a resolved acquisition and
%   records how. Every event moves later by exactly dark_samples/rate - a
%   whole number of samples, so each boundary stays on the sample it was
%   quantised to - and the acquisition lengthens by the same amount. The
%   protocol's own lit pre-stimulus time, pulse spacing and post-stimulus
%   time are untouched; nothing lit is added.
%
%   ONE FUNCTION, ONE RESULT. The plan applies this once when it is built,
%   so the waveform preview, preflight, the frozen manifest, the runner, the
%   frame map and the archived record all read the same shifted schedule.
%   Applying it to a schedule that already carries startup_dark verifies
%   instead of shifting twice: the same timing is returned unchanged, and
%   timing that no longer matches the rig (a different rate, clock or
%   bound) is refused, because those samples would no longer be the dark
%   start the plan was checked against.
%
%   startup_baseline_s is still written for readers of older records; it is
%   now the dark interval and startup_baseline_illuminated says so.
arguments
    protocol (1,1) struct
    startup (1,1) struct
end
if ~startup.required, return; end
if isfield(protocol,"startup_dark")
    previous=protocol.startup_dark;
    same=isequal(double(previous.dark_samples),double(startup.dark_samples)) && ...
        isequal(double(previous.nominal_rate_hz),double(startup.nominal_rate_hz)) && ...
        strcmpi(string(previous.clock_source),string(startup.clock_source));
    if ~startup.ready || ~same
        error("adaptive_optopatch:StartupTimingChanged", ...
            "This acquisition was planned with a %g-sample dark start at " + ...
            "%g Hz on %s, but the rig now resolves %s. Update the plan.", ...
            previous.dark_samples,previous.nominal_rate_hz, ...
            previous.clock_source,describe(startup));
    end
    return
end
if ~startup.ready
    error("adaptive_optopatch:StartupTimingUnverified","%s", ...
        strjoin(startup.issues,newline));
end
shift=startup.dark_nominal_s;
events=protocol.events;
firstOnset=NaN;
if height(events)>0, firstOnset=min(double(events.onset_s)); end
events.onset_s=events.onset_s+shift;
events.offset_s=events.offset_s+shift;
protocol.events=events;
protocol.acquisition_duration_s=protocol.acquisition_duration_s+shift;
record=startup;
record.lit_onset_sample=startup.dark_samples;
record.lit_onset_nominal_s=shift;
record.prestimulus_lit_nominal_s=firstOnset;
record.prestimulus_lit_samples=round(firstOnset*startup.nominal_rate_hz);
record.minimum_physical_prestimulus_lit_s=record.prestimulus_lit_samples/ ...
    startup.maximum_rate_hz;
protocol.startup_dark=record;
protocol.startup_baseline_s=shift;
protocol.startup_baseline_illuminated=false;
end

function text=describe(startup)
if ~startup.ready
    text="unverified timing ("+strjoin(startup.issues," ")+")";
else
    text=sprintf("%g samples at %g Hz on %s",startup.dark_samples, ...
        startup.nominal_rate_hz,startup.clock_source);
end
end
