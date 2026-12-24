%%% @doc
%%%    Run a chip from a window.
%%%
%%%    space run/stop, s half a clock cycle, n next instruction,
%%%    b half a clock cycle back, r reset, < > slower/faster,
%%%    h show high nodes on/off
%%% @end
-module(trasim_run).

-export([new/2, key/2, type/2, tick/2]).
-export([running/1, idle/1, speed/1, chip/1, status/1, states/1, high_color/1]).

-define(MAX_SPEED, 16#10000).
-define(SLICE, 32).  %% half cycles between looking at the clock

-record(run,
	{
	 chip,
	 running = false :: boolean(),
	 speed = 1 :: integer(),         %% half cycles per tick
	 show = true :: boolean()
	}).

%% Opts as trasim_chip:new/2 and
%%   run => boolean()       start at once
%%   speed => integer()|max half clock cycles for each frame
new(Cpu, Opts) ->
    #run { chip = trasim_chip:new(Cpu, Opts),
	   running = maps:get(run, Opts, false),
	   speed = case maps:get(speed, Opts, 1) of
		       max -> ?MAX_SPEED;
		       N -> max(1, min(?MAX_SPEED, N))
		   end }.

%% returns the argument when nothing is changed
key($\s, R = #run{running=Run}) -> R#run{ running = not Run };
key($s, R = #run{chip=C}) -> stop(R, trasim_chip:step(C));
key($n, R = #run{chip=C}) -> stop(R, trasim_chip:step_instruction(C));
key($b, R = #run{chip=C}) -> stop(R, trasim_chip:back(C));
key($r, R = #run{chip=C}) -> R#run{ chip = trasim_chip:reset(C) };
key($>, R = #run{speed=N}) -> R#run{ speed = min(?MAX_SPEED, 2*N) };
key($<, R = #run{speed=N}) -> R#run{ speed = max(1, N div 2) };
key($h, R = #run{show=Show}) -> R#run{ show = not Show };
key(_, R) -> R.

stop(R, C) -> R#run{ chip = C, running = false }.

%% a character to the device
type(Char, R = #run{chip=C}) -> R#run{ chip = trasim_chip:key(Char, C) }.

%% run for a frame, at most Ms milli seconds
tick(Ms, R = #run{running=true,chip=C,speed=N}) ->
    R#run{ chip = steps(N, C, erlang:monotonic_time(millisecond) + Ms) };
tick(_Ms, R) -> R.

steps(N, C, _End) when N =< ?SLICE -> trasim_chip:step(C, N);
steps(N, C, End) ->
    C1 = trasim_chip:step(C, ?SLICE),
    case erlang:monotonic_time(millisecond) >= End of
	true -> C1;
	false -> steps(N-?SLICE, C1, End)
    end.

running(#run{running=Run}) -> Run.

%% only waiting for a key
idle(#run{chip=C}) -> trasim_chip:idle(C).

chip(#run{chip=C}) -> C.

speed(#run{speed=?MAX_SPEED}) -> "max";
speed(#run{speed=N}) -> integer_to_list(N).

status(#run{chip=C}) -> trasim_chip:status(C).

%% one byte per node, 1 is high. All low when high nodes are not shown
states(#run{chip=C,show=true}) -> trasim_chip:states(C);
states(#run{chip=C,show=false}) ->
    binary:copy(<<0>>, byte_size(trasim_chip:states(C))).

%% the layer color of a high node, 40% rgb(255,0,64) as in visual6502
high_color({_A,R,G,B}) -> high_color({R,G,B});
high_color({R,G,B}) ->
    {round(0.6*R + 0.4*255), round(0.6*G), round(0.6*B + 0.4*64)}.
