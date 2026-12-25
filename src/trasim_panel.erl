%%% @doc
%%%    The sidebar: registers, flags, stack and the screen of the device
%%% @end
-module(trasim_panel).

-export([font/0, width/2, draw/5]).

-define(BACKGROUND, {30,33,38}).
-define(SCREEN,     {12,20,14}).
-define(LABEL,      {130,140,150}).
-define(TEXT,       {225,228,232}).
-define(ON,         {255,140,90}).
-define(OFF,        {80,86,94}).
-define(GREEN,      {110,235,130}).
-define(MARGIN, 10).
-define(MIN_COLS, 26).
-define(STACK, 6).

font() ->
    {ok,Font} = epx_font:match([{name,"Courier New"},{size,14}]),
    {W,H} = epx_font:dimension(Font, "0"),
    #{ font => Font, w => W, h => H, ascent => epx:font_info(Font, ascent) }.

%% pixels needed
width(#{w := W}, Run) ->
    Cols = case trasim_chip:screen(trasim_run:chip(Run)) of
	       none -> ?MIN_COLS;
	       {C,_,_} -> max(?MIN_COLS, C+1)
	   end,
    Cols*W + 2*?MARGIN.

%% Typing is true when the keys go to the device
draw(Pixels, Rect={X0,Y0,_,_}, F=#{h := H}, Run, Typing) ->
    C = trasim_run:chip(Run),
    fill(Pixels, Rect, ?BACKGROUND),
    X = X0+?MARGIN,
    Y1 = lines(Pixels, F, X, Y0+?MARGIN, state(C, Run)),
    Y2 = lines(Pixels, F, X, Y1 + H div 2, stack(C)),
    case trasim_chip:screen(C) of
	none -> ok;
	Screen -> screen(Pixels, F, X, Y2 + H div 2, Screen, Typing)
    end.

state(C, Run) ->
    {Clk,Rw,A,D} = trasim_chip:bus(C),
    [[{?LABEL,"cycle "},{?TEXT,integer_to_list(trasim_chip:cycle(C) div 2)},
      {?LABEL,case Clk of 1 -> "  high"; 0 -> "  low" end}],
     [case trasim_run:running(Run) of
	  true -> {?GREEN,"running"};
	  false -> {?ON,"stopped"}
      end,
      {?LABEL,"  speed "},{?TEXT,trasim_run:speed(Run)}],
     [{?LABEL,"bus   "},{?TEXT,hex(A,16)},
      {?LABEL,case Rw of $r -> " -> "; $w -> " <- "; _ -> "    " end},
      {?TEXT,hex(D,8)}],
     []] ++
	pairs([[{?LABEL,string:pad(string:uppercase(atom_to_list(R)),3)},
		{?TEXT,string:pad(hex(V,Bits), 6)}] ||
		  {R,V,Bits} <- trasim_chip:regs(C), R =/= p, R =/= f]) ++
	[[{?LABEL,"flags "} |
	  [{case V of _ when L =:= $- -> ?OFF; 1 -> ?ON; 0 -> ?OFF end,[L]} ||
	      {L,V} <- trasim_chip:flags(C)]]].

pairs([A,B|L]) -> [A++B|pairs(L)];
pairs(L) -> L.

%% always the same height, or what is below moves with the stack
stack(C) ->
    Lines = case trasim_chip:stack(C, 2*?STACK) of
		[] -> [[{?OFF,"empty"}]];
		L -> pairs([[{?LABEL,hex(A,16)++" "},
			     {?TEXT,string:pad(hex(D,8),6)}] || {A,D} <- L])
	    end,
    [[{?LABEL,"stack"}] | Lines] ++
	lists:duplicate(?STACK - length(Lines), []).

screen(Pixels, F=#{w := W, h := H}, X, Y, {Cols,Rows,Lines}, Typing) ->
    Y1 = lines(Pixels, F, X, Y,
	       [if Typing -> [{?GREEN,"keyboard: here"},{?LABEL," (Tab: chip)"}];
		   true -> [{?LABEL,"keyboard: chip (Tab: here)"}]
		end]),
    fill(Pixels, {X-4,Y1,(Cols+1)*W+8,Rows*H+8}, ?SCREEN),
    Y2 = lines(Pixels, F, X, Y1+4, [[{?GREEN,L}] || L <- Lines]),
    Cx = X + length(lists:last(Lines))*W,
    if Typing -> fill(Pixels, {Cx,Y2-H,W,H}, ?GREEN);
       true -> fill(Pixels, {Cx,Y2-2,W,2}, ?GREEN)
    end.

fill(Pixels, Rect, Color) ->
    epx_gc:set_fill_style(solid),
    epx_gc:set_fill_color(Color),
    epx_gc:set_border_width(0),
    epx:draw_rectangle(Pixels, Rect).

lines(Pixels, F=#{h := H}, X, Y, [Line|Lines]) ->
    line(Pixels, F, X, Y, Line),
    lines(Pixels, F, X, Y+H, Lines);
lines(_Pixels, _F, _X, Y, []) -> Y.

line(Pixels, F=#{font := Font, w := W, ascent := Ascent}, X, Y, [{Color,Text0}|Ts]) ->
    Text = lists:flatten(Text0),
    {R,G,B} = Color,
    epx_gc:set_font(Font),
    epx_gc:set_foreground_color({0,R,G,B}),
    epx:draw_string(Pixels, X, Y+Ascent, Text),
    line(Pixels, F, X+length(Text)*W, Y, Ts);
line(_Pixels, _F, _X, _Y, []) -> ok.

hex(V, Bits) ->
    string:right(integer_to_list(V,16), Bits div 4, $0).
