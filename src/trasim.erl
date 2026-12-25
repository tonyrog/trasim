%%% @author Tony Rogvall <tony@rogvall.se>
%%% @copyright (C) 2021, Tony Rogvall
%%% @doc
%%%    Transistor sim
%%% @end
%%% Created : 19 Aug 2021 by Tony Rogvall <tony@rogvall.se>

-module(trasim).

-export([load_cpu/1]).

-export([show/1, show/2, show/3, show_cpu/1, show_cpu/2, show_cpu/3]).
-export([basic/0, basic/1]).
%% used by trasim_glp
-export([cpu_name/1, cpu_box/1, cpu_segments/1, layer_color/1]).
%% used by trasim_chip
-export([cpu_names/1, cpu_net/1]).
%% epxw behaviour
-export([init/1, draw/3, draw/4, configure/2, terminate/2]).
-export([command/3, key_press/2, button_press/2, button_release/2, motion/2]).
-export([handle_info/2]).

-include_lib("epx/include/epx_menu.hrl").

-type node_id() :: integer().
-type trans_id() :: integer().

-type tnode() :: #{ node_id => node_id(),
		    pullup  => boolean(),
		    layer => integer(),
		    segs => [integer()],
		    state => boolean(),
		    gates => [trans_id()],
		    c1c2s => [trans_id()]
		    }.

-type cfg() :: #{ vcc => atom(),   %% name (in ndef) used for vcc 
		  gnd => atom(),   %% name (in ndef) used for gnd
		  layers => #{ atom() => integer() }  %% layer name mapping
		}.

-record(box,
	{
	 xmin :: integer(),
	 xmax :: integer(),
	 ymin :: integer(),
	 ymax :: integer()
	}).

-record(geom,
	{
	 width1 :: integer(),
	 width2 :: integer(),
	 length :: integer(),
	 nsegs  :: integer(),
	 area   :: integer()
	}).

-record(transistor,
	{ id   :: integer(),
	  name :: string(),
	  on   :: boolean(),
	  gate :: node_id(),
	  c1   :: node_id(),
	  c2   :: node_id(),
	  box  :: #box{},
	  geom :: #geom{},
	  weak :: boolean()
	}).

-record(segment,
	{
	 id     :: node_id(),
	 pullup :: boolean(),
	 layer  :: 0..5,
	 ds     :: [number()],   %% dx,dy list
	 poly   :: epx:epx_poly()
	}).

%% if-then-else macro
-define(IF(C,T), (if (C) -> (T); true -> ok end)).
-define(IF(C,T,E), (if (C) -> (T); true -> (E) end)).

-type box() :: {number(),number(),number(),number()}.

-record(cpu,
	{
	 name  :: string(),                     %% cpu name
	 gnd,      %% names['gnd']
	 vcc,      %% names['vcc']
	 cfg   :: cfg(),                        %% cpu config
	 names :: #{ atom() => node_id() },     %% node names
	 segdefs :: { #segment{} },             %% array of segments
	 box :: box(),                          %% bounding box
	 nodes :: #{ node_id() => tnode() },    %% segment nodes
	 transistors :: { #transistor{} }
	}).

-record(s,
	{
	 cpu :: #cpu{},
	 gl,                               %% trasim_glp when it draws
	 run,                              %% trasim_run
	 states :: binary(),               %% node_id() => 0|1
	 font,                             %% trasim_panel
	 bar :: integer(),                 %% width of the sidebar
	 typing = false :: boolean(),      %% keys go to the device
	 ctrl = false :: boolean(),        %% ctrl is down
	 drag = none :: none | {number(),number()},
	 fit = true :: boolean(),          %% fit when the size is known
	 tick = false :: boolean(),        %% tick is sent
	 draw_time = 0 :: integer(),       %% ms for the last frame
	 outline = false :: boolean(),
	 selected = 2#000000 :: integer()  %% layer(s) selected
	}).

-define(STATUS_BAR, 18).
-define(MIN_SCALE, 0.01).
-define(MAX_SCALE, 100.0).
%% ms to simulate for each frame at full speed
-define(MIN_RUN, 20).
-define(MAX_RUN, 200).
-define(IDLE_TIME, 100).
-define(CTRL_C, 3).  %% always to the device

-spec load_cpu(CpuName::string()) -> #cpu{}.


load_cpu(CpuName) ->
    CfgFileName = filename:join(code:priv_dir(?MODULE), CpuName++".cfg"),
    {ok,[Cfg]} = file:consult(CfgFileName),
    NameFileName = filename:join(code:priv_dir(?MODULE), CpuName++".ndef"),
    {ok,[Names]} = file:consult(NameFileName),
    GndName = maps:get(gnd, Cfg),
    VccName = maps:get(vcc, Cfg),
    GND = maps:get(GndName, Names),
    VCC = maps:get(VccName, Names),
    {Box,SegDefs,Nodes} = load_nodes(CpuName,GND,VCC),
    {Trans,Nodes1} = load_transistors(CpuName,GND,VCC,Nodes),
    #cpu {
       name = CpuName,
       gnd = GND,
       vcc = VCC,
       cfg = Cfg,
       names = Names,
       segdefs = SegDefs,
       nodes = Nodes1,
       box = Box,
       transistors = Trans
      }.
    
load_nodes(CpuName,GND,VCC) ->
    FileName = filename:join(code:priv_dir(?MODULE), CpuName++".sdef"),
    {ok, [SegDefs]} = file:consult(FileName),
    load_segs(SegDefs,GND,VCC,#{},{undef,undef,0,0},[]).

load_segs([[NodeId,PullUpChar,Layer|Ds]|SegDefs],GND,VCC,TMap,Box,Acc) ->
    PullUp = PullUpChar =:= '+',
    TNode = #{ segs := SegList} = load_tnode(NodeId,PullUp,Layer,TMap),
    Poly = epx:poly_create(Ds),
    {Xmin,Xmax,Ymin,Ymax} = epx:poly_info(Poly,box),
    PolyBox = {Xmin,Ymin,Xmax,Ymax},
    Box1 = union_box(PolyBox, Box),
    Seg = #segment { id = NodeId,pullup = PullUp,layer = Layer, ds = Ds,
		     poly = Poly },
    TMap1 = if NodeId =:= GND; NodeId =:= VCC ->
		    maps:put(NodeId, TNode, TMap);
	       true ->
		    TNode1 = TNode#{ segs => [Seg|SegList] },
		    maps:put(NodeId, TNode1, TMap)
	    end,
    load_segs(SegDefs,GND,VCC,TMap1,Box1,[Seg|Acc]);
load_segs([],_GND,_VCC,TMap, Box, Acc) ->
    {Box, list_to_tuple(lists:reverse(Acc)), TMap}.

load_tnode(NodeId, PullUp, Layer, TMap) ->
    case maps:find(NodeId, TMap) of
	error ->
	    #{ node_id => NodeId,
	       pullup => PullUp,
	       layer => Layer,
	       segs => [],
	       state => false,
	       gates => [],
	       c1c2s => []
	     };
	{ok,TNode} ->
	    TNode
    end.

load_transistors(CpuName,GND,VCC,Nodes) ->
    FileName = filename:join(code:priv_dir(?MODULE), CpuName++".tdef"),
    {ok, [L]} = file:consult(FileName),
    load_transistors_(L,1,GND,VCC,[],Nodes).

load_transistors_([[Gate,C1_0,C2_0,
		  [X0,X1,Y0,Y1],
		  [W1,W2,Len,NSegs,Area]|Ts]|Tail],
		  TNum,GND,VCC,TArray,Nodes) ->
    {C1_1,C2_1} = ?IF(C1_0 =:= GND,{C2_0,GND},{C1_0,C2_0}),
    {C1_2,C2_2} = ?IF(C1_1 =:= VCC,{C2_1,VCC},{C1_1,C2_1}),
    Name = [$t|integer_to_list(TNum)],
    Trans = #transistor{ id = TNum,
			 name = Name,
			 on = false,
			 gate = Gate,
			 c1 = C1_2,
			 c2 = C2_2,
			 box = #box { xmin=X0,xmax=X1,ymin=Y0,ymax=Y1},
			 geom = #geom {width1=W1,width2=W2,
				       length=Len,nsegs=NSegs,area=Area},
			 weak = case Ts of
				    [] -> false;
				    [true] -> true;
				    [false] -> false
				end
		       },
    Nodes1 = push_gate(Gate, TNum, Nodes),
    Nodes2 = push_c1c2s(C1_2, TNum, Nodes1),
    Nodes3 = push_c1c2s(C2_2, TNum, Nodes2),
    load_transistors_(Tail,TNum+1,GND,VCC,[Trans|TArray],Nodes3);
load_transistors_([], _TNum,_GND,_VCC, TArray, Nodes) ->
    {list_to_tuple(lists:reverse(TArray)), Nodes}.

push_gate(NID, TNum, Nodes) ->
    TNode = #{ gates := TransList } = maps:get(NID, Nodes),
    TNode1 = TNode#{ gates => [TNum|TransList] },
    maps:put(NID, TNode1, Nodes).

push_c1c2s(NID, TNum, Nodes) ->
    TNode = #{ c1c2s := TransList } = maps:get(NID, Nodes),
    TNode1 = TNode#{ c1c2s => [TNum|TransList] },
    maps:put(NID, TNode1, Nodes).

union_box({Ax0,Ay0,Ax1,Ay1}, {Bx0,By0,Bx1,By1}) ->
    {min(Ax0,Bx0), min(Ay0,By0),max(Ax1,Bx1), max(Ay1,By1)}.

%%
%% Code that draws cpu / epxw server part (could be it's own module)
%%

show(CpuName) ->
    show(CpuName, epx).

%% epx draws in software, glp with OpenGL
-spec show(CpuName::string(), Backend::epx|glp) -> {ok,pid()} | {error,term()}.
show(CpuName, Backend) ->
    show(CpuName, Backend, #{}).

%% Opts are the program to run, see trasim_chip:new/2 and trasim_run:new/2.
%% A binary file is loaded and run with
%%   trasim:show("6502", glp, #{ load => [{16#c000,"file.bin"}],
%%                               start => 16#c000 })
%%
%% Keys:  1-6 layer on/off, o outline, + - zoom, arrows scroll,
%%        f fit the window, q quit, and the keys in trasim_run.
%%        Tab moves the keyboard between these and the device
%% Mouse: left drag scroll, wheel zoom, click in the sidebar to type there
show(CpuName, Backend, Opts) ->
    show_cpu(load_cpu(CpuName), Backend, Opts).

show_cpu(Cpu, Backend) -> show_cpu(Cpu, Backend, #{}).

show_cpu(Cpu, Backend, Opts) when is_record(Cpu, cpu),
				  Backend =:= epx orelse Backend =:= glp ->
    epx:start(),
    Run = trasim_run:new(Cpu, Opts),  %% stop here if there is no file
    Bar = trasim_panel:width(trasim_panel:font(), Run),
    epxw:start(?MODULE, [Cpu,Backend,Opts],
	       [{title, "trasim " ++ Cpu#cpu.name},
		{screen_color, grey2},
		%% the size of the window, with the bars
		{width,800+Bar},{height,800+?STATUS_BAR},
		{right_bar,Bar},{bottom_bar,?STATUS_BAR},
		{bottom_bar_color,grey10},{status_font_color,grey2},
		%% the wheel is zoom, arrows are taken care of here
		{scroll_xstep,0},{scroll_ystep,0},
		{selection_alpha,0},{selection_border_width,0}]).

%% Apple 1 basic. Type in the sidebar, ctrl-C stops a program
basic() -> basic(epx).

basic(Backend) ->
    show("6502", Backend,
	 #{ load => [{16#e000,"apple1basic.bin"}], start => 16#e000,
	    device => {trasim_apple1, #{ keyin => 16#e006 }},
	    run => true, speed => max }).

cpu_name(#cpu{name=Name}) -> Name.

cpu_box(#cpu{box=Box}) -> Box.

cpu_names(#cpu{names=Names}) -> Names.

%% nodes and transistors, as trasim_sim:net/1 wants them. The weak
%% transistors are pullups and are left out, as in visual6502.
cpu_net(#cpu{gnd=GND,vcc=VCC,nodes=Nodes,transistors=Trans}) ->
    #{ gnd => GND, vcc => VCC,
       nodes => [{Id,Up} || {Id,#{pullup := Up}} <- maps:to_list(Nodes)],
       transistors => [{G,C1,C2} ||
			  #transistor{gate=G,c1=C1,c2=C2,weak=false} <-
			      tuple_to_list(Trans)] }.

%% in drawing order
cpu_segments(#cpu{segdefs=Segs}) ->
    [{Id,L,Ds} || #segment{id=Id,layer=L,ds=Ds} <- tuple_to_list(Segs)].

%% {R,G,B} or {A,R,G,B}
layer_color(L) ->
    element(L+1,
	    {{16#66,16#80,16#80,16#c0},  %% 1
	     {16#ff,16#ff,16#00},        %% 2
	     {16#ff,16#00,16#ff},        %% 3
	     {16#4d,16#ff,16#4d},        %% 4
	     {16#ff,16#4d,16#4d},        %% 5
	     {16#80,16#1a,16#c0},        %% 6
	     {16#BF,16#80,16#00,16#ff}}).

show_cpu(Cpu) -> show_cpu(Cpu, epx).


init([Cpu,Backend,Opts]) ->
    Run = trasim_run:new(Cpu, Opts),
    {_Xmin,_Ymin,Xmax,Ymax} = Cpu#cpu.box,
    epxw:set_view_size(Xmax, Ymax),
    Font = trasim_panel:font(),
    GL = case Backend of
	     glp -> trasim_glp:open(Cpu);
	     epx -> undefined
	 end,
    S = #s { cpu = Cpu, gl = GL, selected = 2#1, run = Run, font = Font,
	     bar = trasim_panel:width(Font, Run),
	     typing = is_map_key(device, Opts),
	     states = trasim_run:states(Run) },
    {ok, help(S)}.

terminate(_Reason, #s{gl=undefined}) -> ok;
terminate(_Reason, #s{gl=GL}) -> trasim_glp:close(GL).

configure(_Rect, S = #s{fit=true}) -> fit(S#s { fit = false });
configure(_Rect, S) -> S.

help(S) ->
    epxw:set_status_text(
      if S#s.typing -> "keys go to the program, ctrl-C break, Tab: keys to the chip";
	 true -> "space run/stop  s half cycle  n instruction  b back  r reset  "
		     "< > speed  h high nodes  1-6 layers  o outline  f fit  "
		     "+ - zoom  q quit"
      end),
    S.

%% The keys are handled in key_press, epxw does nothing. This is called
%% first, and only epxw knows if ctrl is down when another key is pressed
command(_Sym, Mod, S) -> {noreply, S#s { ctrl = Mod#keymod.ctrl }}.

key_press({key_press,$\t,_Mod,_Code}, S) ->
    typing(not S#s.typing, S);
key_press({key_press,Sym,_Mod,_Code}, S = #s{typing=Typing}) ->
    case char(Sym, S#s.ctrl) of
	?CTRL_C -> type(?CTRL_C, S);
	none when Typing -> S;
	Char when Typing -> type(Char, S);
	_ -> key(Sym, S)
    end;
key_press(_, S) -> S.

type(Char, S) ->
    changed(S#s { run = trasim_run:type(Char, S#s.run) }).

%% ctrl, shift and other special keys are atoms or above 255. With ctrl
%% some backends send the letter and some the control code
char(Sym, Ctrl) when is_integer(Sym), Sym < 256 ->
    if Ctrl -> Sym band 16#1f;
       true -> Sym
    end;
char(_Sym, _Ctrl) -> none.

%% there must be something to type to
typing(Typing, S) ->
    case trasim_chip:screen(trasim_run:chip(S#s.run)) of
	none -> S;
	_ -> changed(help(S#s { typing = Typing }))
    end.

changed(S) ->
    epxw:invalidate(),
    S.

key($q, S) -> self() ! quit, S;
key($f, S) -> fit(S);
key($o, S = #s{outline=Out}) -> changed(S#s { outline = not Out });
key(K, S = #s{selected=Sel}) when K >= $1, K =< $6 ->
    changed(S#s { selected = Sel bxor (1 bsl (K-$1)) });
key(K, S) when K =:= $+; K =:= $= -> zoom_center(1.25, S);
key($-, S) -> zoom_center(0.8, S);
key(left, S) -> scroll(-0.1, 0, S);
key(right, S) -> scroll(0.1, 0, S);
key(up, S) -> scroll(0, -0.1, S);
key(down, S) -> scroll(0, 0.1, S);
key(K, S) -> run(trasim_run:key(K, S#s.run), S).

button_press({button_press,Bs,Pos}, S) ->
    {X,Y} = xy(Pos),
    case {lists:member(wheel_up,Bs), lists:member(wheel_down,Bs),
	  lists:member(left,Bs)} of
	{true,_,_} -> zoom(1.25, X, Y, S);
	{_,true,_} -> zoom(0.8, X, Y, S);
	{_,_,true} ->
	    case epxw:view_to_window_x(X) >= epxw:width() - S#s.bar of
		true -> typing(true, S);
		false -> S#s { drag = {X,Y} }
	    end;
	_ -> S
    end.

button_release(_, S) -> S#s { drag = none }.

%% keep the point under the mouse
motion({motion,_,Pos}, S = #s{drag={X0,Y0}}) ->
    {X,Y} = xy(Pos),
    set_pos(epxw:view_xpos() + X0 - X, epxw:view_ypos() + Y0 - Y, S);
motion(_, S) -> S.

xy({X,Y}) -> {X,Y};
xy({X,Y,_}) -> {X,Y}.

%% part of what is visible
scroll(Fx, Fy, S) ->
    {X,Y,W,H} = epxw:visible_rect(),
    set_pos(X + Fx*W, Y + Fy*H, S).

set_pos(X, Y, S) ->
    epxw:set_view_pos(max(0, X), max(0, Y)),
    changed(S).

zoom_center(F, S) ->
    {X,Y,W,H} = epxw:visible_rect(),
    zoom(F, X+W/2, Y+H/2, S).

%% zoom around a point in the view
zoom(F, X, Y, S) ->
    {Scale,_} = epxw:scale(),
    Scale1 = min(?MAX_SCALE, max(?MIN_SCALE, Scale*F)),
    {X0,Y0} = epxw:view_pos(),
    epxw:set_scale(Scale1, Scale1),
    set_pos(X - (X-X0)*Scale/Scale1, Y - (Y-Y0)*Scale/Scale1, S).

fit(S = #s{cpu=#cpu{box={_,_,Xmax,Ymax}}, bar=Bar}) ->
    W = epxw:width() - Bar,
    H = epxw:height() - ?STATUS_BAR,
    Scale = max(?MIN_SCALE, min(W/Xmax, H/Ymax)),
    epxw:set_scale(Scale, Scale),
    set_pos(0, 0, S).

handle_info(tick, S = #s{draw_time=T}) ->
    Ms = max(?MIN_RUN, min(?MAX_RUN, 2*T)),
    {noreply, run(trasim_run:tick(Ms, S#s.run), S#s { tick = false })};
handle_info(quit, S) ->
    {stop, normal, S};
handle_info(_, S) ->
    {noreply, S}.

run(Run, S) when Run =:= S#s.run -> S;
run(Run, S) -> changed(S#s { run = Run }).

draw(Pixels, _DirtyRect, S = #s{run=Run}) ->
    T0 = erlang:monotonic_time(millisecond),
    S1 = draw_cpu(Pixels, S#s { states = trasim_run:states(Run) }),
    S2 = S1#s { draw_time = erlang:monotonic_time(millisecond) - T0 },
    %% next step when this one is drawn
    case trasim_run:running(Run) andalso not S#s.tick of
	true ->
	    case trasim_run:idle(Run) of
		true -> erlang:send_after(?IDLE_TIME, self(), tick);
		false -> self() ! tick
	    end,
	    S2#s { tick = true };
	false -> S2
    end.

%% the sidebar
draw(right, Pixels, Rect, S) ->
    trasim_panel:draw(Pixels, Rect, S#s.font, S#s.run, S#s.typing),
    S;
draw(_, _Pixels, _Rect, S) ->
    S.

draw_cpu(Screen, S = #s{ gl = undefined, cpu = Cpu, selected = Sel,
			 outline = Out, states = States }) ->
    N = tuple_size(Cpu#cpu.segdefs),
    epx_gc:set_fill_style(solid),
    epx_gc:set_fill_color(green),
    %% io:format("draw ~w segsdefs area = ~w\n", [N, DirtyRect]),
    draw_segments(Screen, 1, N, States, Cpu#cpu.segdefs, Sel, Out),
    S;
draw_cpu(Pixels, S = #s{ gl = GL }) ->
    {X,Y,W,H} = epxw:visible_rect(),
    {Scale,_} = epxw:scale(),
    Rect = {round(epxw:view_to_window_x(X)), round(epxw:view_to_window_y(Y)),
	    round(W*Scale), round(H*Scale)},
    View = #{ scale => Scale, xpos => X, ypos => Y, selected => S#s.selected,
	      outline => S#s.outline, states => S#s.states },
    S#s { gl = trasim_glp:draw(Pixels, Rect, View, GL) }.

draw_segments(Screen, I, N, States, SegDefs, Sel, Out) when I =< N ->
    Seg = element(I, SegDefs),
    draw_segment(Screen, Seg, States, Sel, Out),
    draw_segments(Screen, I+1, N, States, SegDefs, Sel, Out);
draw_segments(_Screen, _, _, _States, _SegDefs, _Sel, _Out) ->
    ok.

draw_segment(Screen, #segment { id=Id, layer=L, poly=Poly }, States,
	     Sel, Outline) ->
    if (Sel bsr L) band 1 =:= 1 ->
	    Color = case binary:at(States, Id) of
			1 -> trasim_run:high_color(layer_color(L));
			0 -> layer_color(L)
		    end,
	    if Outline ->
		    epx_gc:set_foreground_color(Color),
		    epx_gc:set_fill_style(none);
	       true ->
		    epx_gc:set_fill_color(Color),
		    epx_gc:set_foreground_color(Color),
		    epx_gc:set_fill_style(solid)
	    end,
	    epx:poly_draw(Poly, Screen, epx_gc:current(), 0, 0);
       true ->
	    ok
    end.

