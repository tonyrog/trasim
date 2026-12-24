%%% @doc
%%%    Switch level simulation of the transistors, after chipsim.js in
%%%    visual6502 (Brian Silverman, Barry Silverman).
%%%
%%%    When a node has changed, the transistors it is the gate of turn on
%%%    or off and the nodes at their ends are calculated again. All nodes
%%%    connected by transistors that are on, a group, get the same value.
%%%
%%%    The simulation state is mutable (atomics), use save/1 and restore/2
%%%    to go back in time. The order nodes are visited in is the same as
%%%    in chipsim.js, a charge shared by floating nodes depends on it.
%%%
%%%    trasim_nif does the same in C when it is there. The code here is
%%%    what it is compared with, new(Net, erlang) uses that.
%%% @end
-module(trasim_sim).

-export([net/1]).
-export([new/1, new/2, reset/1, recalc_all/1]).
-export([set/2, get/2, bits/2, high/2, low/2]).
-export([save/1, restore/2, states/1]).
-export([info/1]).
-export_type([net/0, sim/0]).

-type node_id() :: non_neg_integer().

-record(net,
	{
	 size  :: integer(),        %% largest node id + 1
	 gnd   :: node_id(),
	 vcc   :: node_id(),
	 float :: any | largest,    %% value of floating nodes
	 nodes :: [node_id()],      %% all but gnd and vcc
	 pullup :: [node_id()],
	 gates :: tuple(),          %% node => [{C1,C2}], ends of transistors
	 chans :: tuple()           %% node => [{Gate,Other}]
	}).
-type net() :: #net{}.

-record(sim,
	{
	 net   :: net(),
	 nif   :: undefined | reference(), %% trasim_nif, the rest is not used
	 state :: undefined | atomics:atomics_ref(),  %% 0|1
	 pull  :: undefined | atomics:atomics_ref(),  %% ?NONE|?UP|?DOWN
	 mark  :: undefined | atomics:atomics_ref(),  %% last group it was seen in
	 queued :: undefined | atomics:atomics_ref(), %% last list it was put in
	 seq   :: undefined | atomics:atomics_ref()
	}).
-type sim() :: #sim{}.

-define(NONE, 0).
-define(UP,   1).
-define(DOWN, 2).
-define(MAX_ITER, 100).  %% as in chipsim.js

-define(get(A,N), atomics:get(A,(N)+1)).
-define(put(A,N,V), atomics:put(A,(N)+1,V)).

%% nodes: [{Id,PullUp}], transistors: [{Gate,C1,C2}] in definition order
-spec net(#{ gnd => node_id(), vcc => node_id(), float => any|largest,
	     nodes => [{node_id(),boolean()}],
	     transistors => [{node_id(),node_id(),node_id()}] }) -> net().
net(#{gnd := Gnd, vcc := Vcc, float := Float, nodes := Nodes,
      transistors := Trans}) ->
    Size = lists:max([Id || {Id,_} <- Nodes]) + 1,
    {Gates, Chans} =
	lists:foldr(
	  fun({G,C1,C2}, {Gs,Cs}) ->
		  Cs1 = push(C2, {G,C1}, Cs),
		  {push(G, {C1,C2}, Gs), push(C1, {G,C2}, Cs1)}
	  end, {#{}, #{}}, Trans),
    Tuple = fun(M) -> list_to_tuple([maps:get(I,M,[]) ||
					I <- lists:seq(0,Size-1)]) end,
    #net { size = Size, gnd = Gnd, vcc = Vcc, float = Float,
	   nodes = lists:sort([Id || {Id,_} <- Nodes, Id =/= Gnd, Id =/= Vcc]),
	   pullup = [Id || {Id,true} <- Nodes],
	   gates = Tuple(Gates), chans = Tuple(Chans) }.

push(K, V, M) ->
    M#{ K => [V|maps:get(K, M, [])] }.

%% used by trasim_logic
info(Net) ->
    #{ gnd => Net#net.gnd, vcc => Net#net.vcc, nodes => Net#net.nodes,
       pullup => Net#net.pullup, chans => Net#net.chans }.

-spec new(net()) -> sim().
new(Net) ->
    new(Net, case trasim_nif:loaded() of
		 true -> nif;
		 false -> erlang
	     end).

-spec new(net(), nif|erlang) -> sim().
new(Net, nif) ->
    {GateIx, Gate} = table(Net#net.gates),
    {ChanIx, Chan} = table(Net#net.chans),
    Largest = case Net#net.float of largest -> 1; any -> 0 end,
    reset(#sim { net=Net, nif=trasim_nif:create(Net#net.size, Net#net.gnd,
						Net#net.vcc, Largest,
						GateIx, Gate, ChanIx, Chan) });
new(Net, erlang) ->
    [State,Pull,Mark,Queued] =
	[atomics:new(Net#net.size, [{signed,false}]) || _ <- [1,2,3,4]],
    reset(#sim { net=Net, state=State, pull=Pull, mark=Mark, queued=Queued,
		 seq = atomics:new(1, [{signed,false}]) }).

%% {Index,Pairs} the pairs of node N are Index[N]..Index[N+1]-1
table(Tuple) ->
    L = tuple_to_list(Tuple),
    {Ix,End} = lists:mapfoldl(fun(Ps, I) -> {I, I+length(Ps)} end, 0, L),
    {<< <<I:32/native>> || I <- Ix ++ [End] >>,
     << <<A:32/native,B:32/native>> || Ps <- L, {A,B} <- Ps >>}.

%% All nodes low, no input driven, nothing calculated
reset(Sim = #sim{net=Net}) ->
    Ups = maps:from_keys(Net#net.pullup, true),
    Nodes = lists:seq(0, Net#net.size-1),
    restore(Sim, {<< <<(if N =:= Net#net.vcc -> 1; true -> 0 end)>> ||
			N <- Nodes >>,
		  << <<(case is_map_key(N, Ups) of
			    true -> ?UP;
			    false -> ?NONE
			end)>> || N <- Nodes >>}),
    Sim.

recalc_all(Sim = #sim{nif=undefined}) ->
    recalc(Sim, (Sim#sim.net)#net.nodes);
recalc_all(Sim) ->
    trasim_nif:recalc(Sim#sim.nif, (Sim#sim.net)#net.nodes).

-spec get(sim(), node_id()) -> 0|1.
get(#sim{nif=undefined,state=State}, N) -> ?get(State, N);
get(#sim{nif=Nif}, N) -> trasim_nif:bits(Nif, [N]).

%% the nodes as a number, least significant first
-spec bits(sim(), [node_id()]) -> non_neg_integer().
bits(#sim{nif=undefined,state=State}, Ns) ->
    lists:foldr(fun(N, V) -> 2*V + ?get(State, N) end, 0, Ns);
bits(#sim{nif=Nif}, Ns) -> trasim_nif:bits(Nif, Ns).

high(Sim, N) -> set(Sim, [{N,1}]).
low(Sim, N)  -> set(Sim, [{N,0}]).

%% Drive input nodes and calculate, at the same time
-spec set(sim(), [{node_id(),0|1}]) -> ok.
set(#sim{nif=Nif}, Inputs) when Nif =/= undefined ->
    trasim_nif:set(Nif, Inputs);
set(Sim = #sim{pull=Pull}, Inputs) ->
    [?put(Pull, N, if V =:= 1 -> ?UP; true -> ?DOWN end) || {N,V} <- Inputs],
    recalc(Sim, [N || {N,_} <- Inputs]).

%% One byte per node, 0 or 1
-spec states(sim()) -> binary().
states(#sim{nif=undefined, net=Net, state=State}) ->
    bytes(State, Net#net.size);
states(Sim) ->
    element(1, save(Sim)).

save(#sim{nif=Nif}) when Nif =/= undefined ->
    trasim_nif:save(Nif);
save(#sim{net=Net, state=State, pull=Pull}) ->
    {bytes(State, Net#net.size), bytes(Pull, Net#net.size)}.

restore(#sim{nif=Nif}, {StateBin, PullBin}) when Nif =/= undefined ->
    trasim_nif:restore(Nif, StateBin, PullBin);
restore(#sim{state=State, pull=Pull}, {StateBin, PullBin}) ->
    from_bytes(State, StateBin, 1),
    from_bytes(Pull, PullBin, 1).

bytes(A, Size) ->
    << <<(atomics:get(A,I))>> || I <- lists:seq(1,Size) >>.

from_bytes(A, <<V,Bin/binary>>, I) ->
    atomics:put(A, I, V),
    from_bytes(A, Bin, I+1);
from_bytes(_, <<>>, _) ->
    ok.

%%
%% Calculate the nodes in the list, then those changed by that ...
%%

recalc(Sim, List) -> recalc(Sim, List, ?MAX_ITER).

recalc(_Sim, [], _) -> ok;
recalc(_Sim, _List, 0) -> ok;  %% looping
recalc(Sim, List, I) ->
    Seq = atomics:add_get(Sim#sim.seq, 1, 1),
    recalc(Sim, recalc_nodes(List, Sim, Seq, []), I-1).

recalc_nodes([N|Ns], Sim=#sim{net=#net{gnd=Gnd,vcc=Vcc}}, Seq, Next)
  when N =:= Gnd; N =:= Vcc ->
    recalc_nodes(Ns, Sim, Seq, Next);
recalc_nodes([N|Ns], Sim, Seq, Next) ->
    Group = lists:reverse(group(N, Sim, atomics:add_get(Sim#sim.seq,1,1), [])),
    Value = value(Group, Sim),
    recalc_nodes(Ns, Sim, Seq, update(Group, Value, Sim, Seq, Next));
recalc_nodes([], _Sim, _Seq, Next) ->
    lists:reverse(Next).

%% nodes connected with N, reversed
group(N, Sim=#sim{net=Net, mark=Mark}, Id, Acc) ->
    case ?get(Mark, N) of
	Id -> Acc;
	_ ->
	    ?put(Mark, N, Id),
	    if N =:= Net#net.gnd; N =:= Net#net.vcc -> [N|Acc];
	       true ->
		    group_(element(N+1, Net#net.chans), Sim, Id, [N|Acc])
	    end
    end.

group_([{G,Other}|Ts], Sim, Id, Acc) ->
    case ?get(Sim#sim.state, G) of
	1 -> group_(Ts, Sim, Id, group(Other, Sim, Id, Acc));
	0 -> group_(Ts, Sim, Id, Acc)
    end;
group_([], _Sim, _Id, Acc) ->
    Acc.

value(Group, Sim=#sim{net=Net}) ->
    case lists:member(Net#net.gnd, Group) of
	true -> 0;
	false ->
	    case lists:member(Net#net.vcc, Group) of
		true -> 1;
		false when Net#net.float =:= any -> value_any(Group, Sim);
		false -> value_largest(Group, Group, Sim)
	    end
    end.

%% a floating group is high if any of its nodes was
value_any([N|Ns], Sim) ->
    case ?get(Sim#sim.pull, N) of
	?UP -> 1;
	?DOWN -> 0;
	?NONE ->
	    case ?get(Sim#sim.state, N) of
		1 -> 1;
		0 -> value_any(Ns, Sim)
	    end
    end;
value_any([], _Sim) -> 0.

%% (z80) a floating group gets the value of the node with the most
%% connections, an estimate of the capacitance
value_largest([N|Ns], Group, Sim) ->
    case ?get(Sim#sim.pull, N) of
	?UP -> 1;
	?DOWN -> 0;
	?NONE -> value_largest(Ns, Group, Sim)
    end;
value_largest([], Group, #sim{net=Net,state=State}) ->
    {_,V} = lists:foldl(
	      fun(N, {Max,V}) ->
		      Size = length(element(N+1,Net#net.gates)) +
			  length(element(N+1,Net#net.chans)),
		      if Size > Max -> {Size, ?get(State,N)};
			 true -> {Max,V}
		      end
	      end, {0,0}, Group),
    V.

update([N|Ns], V, Sim=#sim{net=#net{gnd=Gnd,vcc=Vcc}}, Seq, Next)
  when N =:= Gnd; N =:= Vcc ->  %% never change
    update(Ns, V, Sim, Seq, Next);
update([N|Ns], V, Sim=#sim{net=Net,state=State}, Seq, Next) ->
    case ?get(State, N) of
	V -> update(Ns, V, Sim, Seq, Next);
	_ ->
	    ?put(State, N, V),
	    Next1 = switch(element(N+1,Net#net.gates), V,
			   Sim#sim.queued, Seq, Next),
	    update(Ns, V, Sim, Seq, Next1)
    end;
update([], _V, _Sim, _Seq, Next) ->
    Next.

%% transistors turned on (1) or off (0)
switch([{C1,_C2}|Ts], 1, Queued, Seq, Next) ->
    switch(Ts, 1, Queued, Seq, queue(C1, Queued, Seq, Next));
switch([{C1,C2}|Ts], 0, Queued, Seq, Next) ->
    switch(Ts, 0, Queued, Seq,
	   queue(C2, Queued, Seq, queue(C1, Queued, Seq, Next)));
switch([], _, _, _, Next) ->
    Next.

queue(N, Queued, Seq, Next) ->
    case ?get(Queued, N) of
	Seq -> Next;
	_ -> ?put(Queued, N, Seq), [N|Next]
    end.
