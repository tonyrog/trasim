%%% @doc
%%%    Keyboard and screen of the Apple 1, a 6820 PIA at D010-D013, a
%%%    trasim_device.
%%%
%%%    D010 KBD    the key, bit 7 is always set
%%%    D011 KBDCR  bit 7 is set when there is a key
%%%    D012 DSP    write a character, bit 7 is set when busy (never here)
%%%
%%%    Args: #{ keyin => PC }  only show a key to a read made with this
%%%    program counter. Basic looks for a key while a program runs and
%%%    stops if there is one, with keyin set to where it reads its input
%%%    one can type ahead. ctrl-C is shown to all and drops what is typed
%%%    ahead.
%%% @end
-module(trasim_apple1).

-export([init/1, read/3, write/3, key/2, screen/1, idle/1]).

-define(COLS, 40).
-define(ROWS, 24).
-define(CTRL_C, 3).

-record(s,
	{
	 keyin = any :: any | integer(),
	 keys = [] :: [byte()],
	 last = 0 :: byte(),
	 polls = 0 :: integer(),       %% looked for a key in vain
	 line = "" :: string(),        %% reversed
	 lines = [] :: [string()]      %% above, last first
	}).

init(Args) ->
    #s { keyin = maps:get(keyin, Args, any) }.

%% the PIA is seen at all of D01x,D03x.. DFFx
read(A, PC, S) when A band 16#f010 =:= 16#d010 ->
    case A band 3 of
	0 ->
	    case S#s.keys of
		[K|Ks] -> {K bor 16#80, S#s { keys = Ks, last = K, polls = 0 }};
		[] -> {S#s.last bor 16#80, S}
	    end;
	1 ->
	    case S#s.keys of
		[K|_] when K =:= ?CTRL_C; S#s.keyin =:= any;
			   S#s.keyin =:= PC -> {16#80, S};
		[] when S#s.keyin =:= PC -> {0, S#s { polls = S#s.polls + 1 }};
		[] -> {0, S#s { polls = 0 }};
		_ -> {0, S}
	    end;
	_ -> {0, S}
    end;
read(_, _, _) -> memory.

write(A, D, S) when A band 16#f010 =:= 16#d010 ->
    case A band 3 of
	2 -> put_char(D band 16#7f, S#s { polls = 0 });
	_ -> S
    end;
write(_, _, _) -> memory.

put_char($\r, S) -> S#s { line = "", lines = keep([S#s.line|S#s.lines]) };
put_char(C, S) when C < $\s; C =:= 127 -> S;
put_char(C, S = #s{line=Line}) when length(Line) < ?COLS ->
    S#s { line = [upper(C)|Line] };
put_char(C, S) -> put_char(C, put_char($\r, S)).

keep(Lines) -> lists:sublist(Lines, ?ROWS-1).

%% there is only upper case, and _ is used as backspace
key($\n, S) -> key($\r, S);
key($\b, S) -> key($_, S);
key(127, S) -> key($_, S);
%% not after what is typed ahead, a running program never reads that
key(?CTRL_C, S) -> S#s { keys = [?CTRL_C], polls = 0 };
key(C, S) when C < 128 -> S#s { keys = S#s.keys ++ [upper(C)], polls = 0 };
key(_, S) -> S.

upper(C) when C >= $a, C =< $z -> C - 32;
upper(C) -> C.

screen(S) ->
    {?COLS, ?ROWS, lists:reverse([lists:reverse(L) ||
				     L <- [S#s.line|S#s.lines]])}.

%% it looks for a key many times in a row where it reads its input. Not
%% known without keyin, a running program may look for a key as well
idle(S) -> S#s.keys =:= [] andalso S#s.polls > 20.
