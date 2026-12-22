function startup=startup_dark_timing(profile,globalProps)
%STARTUP_DARK_TIMING How many output samples guarantee the rig's dark start.
%   startup=STARTUP_DARK_TIMING(profile,globalProps) converts the profile's
%   physical dark-start requirement (profile.startup.dark_s, 2.000 s on the
%   Spinning Upright) into a whole number of buffered output samples, using
%   the clock that actually advances those outputs.
%
%   THE CLOCK DECIDES THE ARITHMETIC. Luminos evaluates every waveform at
%   k/rate, with rate the NOMINAL value the protocol states. That is the
%   real sample period only on the DAQ's internal timebase. When the
%   protocol's clock_source is the profile's camera line clock (Spinning
%   Upright: /Dev1/PFI0, the Orca Flash Orange HSYNC), one sample lasts one
%   camera line, so N samples last N/f_line physical seconds, and f_line is
%   faster than nominal on this camera. A physical minimum therefore needs
%   ceil(dark_s * f_max) samples, where f_max is a VERIFIED upper bound on
%   the line clock (profile.daq.sample_clock.maximum_rate_hz, from the rig's
%   commissioning settings). Rounded up to whole samples; never less.
%
%   NOT READY RATHER THAN GUESSED. Without a rate, with a camera clock but no
%   verified bound, or with any other clock_source, startup.ready is false
%   and startup.issues says what to fix. Nothing downstream may apply an
%   unready schedule: apply_startup_dark_schedule refuses it, the plan's
%   preflight reports the issues, and the runner refuses to arm.
%
%   A profile with no startup requirement (Virtual Upright) returns
%   startup.required=false and nothing else applies.
arguments
    profile (1,1) struct
    globalProps
end
startup=struct("schema_version","1.0.0","required",false,"ready",true, ...
    "issues",strings(0,1),"required_dark_s",0,"reason","", ...
    "clock_source","","clock_kind","","nominal_rate_hz",NaN, ...
    "maximum_rate_hz",NaN,"maximum_rate_evidence","", ...
    "dark_samples",0,"dark_nominal_s",0,"minimum_physical_dark_s",0, ...
    "dark_illumination","none");
if ~isfield(profile,"startup"), return; end
startup.required=true;
startup.required_dark_s=double(profile.startup.dark_s);
startup.reason=string(profile.startup.reason);
if isfield(profile,"orange_modulator")
    startup.dark_illumination=string(profile.orange_modulator.name)+ ...
        " held at "+string(profile.orange_modulator.dark_v)+" V";
end
issues=strings(0,1);

rate=NaN;
if isstruct(globalProps) && isscalar(globalProps) && isfield(globalProps,"rate")
    rate=double(globalProps.rate);
end
if ~isscalar(rate) || ~isfinite(rate) || rate<=0
    issues(end+1)="The Spinning Upright takes its DAQ sample rate from the " + ...
        "Luminos Waveforms protocol, and none is loaded (no positive rate). " + ...
        "Open the Waveforms tab and load the acquisition protocol, then " + ...
        "update the plan.";
    startup=not_ready(startup,issues);
    return
end
startup.nominal_rate_hz=rate;

clock="";
if isfield(globalProps,"clock_source"), clock=strip(string(globalProps.clock_source)); end
clock=strip(clock,"left","/");
startup.clock_source=clock;
declared=profile.daq.sample_clock;
if strlength(clock)==0 || any(strcmpi(clock,["OnboardClock","internal"]))
    % The DAQ's own timebase: a sample IS 1/rate.
    startup.clock_kind="daq_internal_timebase";
    maximumRate=rate;
    startup.maximum_rate_evidence="internal timebase: sample period is 1/rate exactly";
elseif strcmpi(clock,strip(string(declared.terminal),"left","/"))
    startup.clock_kind="camera_line_clock";
    maximumRate=double(declared.maximum_rate_hz);
    startup.maximum_rate_evidence=string(declared.maximum_rate_evidence);
    if ~isscalar(maximumRate) || ~isfinite(maximumRate) || maximumRate<=0
        issues(end+1)=sprintf(['The acquisition is clocked from %s (%s), so ' ...
            'its seconds are camera lines, not 1/%g s, and %.3f s of darkness ' ...
            'cannot be guaranteed until the line clock is bounded. Measure the ' ...
            'fastest rate this clock runs at on the rig and record it as ' ...
            'sample_clock_maximum_rate_hz, with its evidence, in ' ...
            'config/rig_settings.local.json (see config/rig_settings.example.json).'], ...
            clock,declared.source,rate,startup.required_dark_s);
        startup=not_ready(startup,issues);
        return
    end
else
    issues(end+1)=sprintf(['The Waveforms protocol clocks the DAQ from %s. ' ...
        'The Spinning Upright profile knows only its camera line clock (%s) ' ...
        'and the DAQ internal timebase, so the length of the dark start ' ...
        'cannot be established. Select %s or the internal clock in the ' ...
        'Waveforms tab.'],clock,declared.terminal,declared.terminal);
    startup=not_ready(startup,issues);
    return
end
startup.maximum_rate_hz=maximumRate;
startup.dark_samples=ceil(startup.required_dark_s*maximumRate-1e-9);
startup.dark_nominal_s=startup.dark_samples/rate;
startup.minimum_physical_dark_s=startup.dark_samples/maximumRate;
end

function startup=not_ready(startup,issues)
startup.ready=false;
startup.issues=issues(:);
startup.dark_samples=NaN;
startup.dark_nominal_s=NaN;
startup.minimum_physical_dark_s=NaN;
end
