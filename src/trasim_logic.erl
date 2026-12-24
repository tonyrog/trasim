%%% @doc
%%%    The transistor net as logic.
%%%
%%%    Nodes that can be connected through transistors, not counting gnd
%%%    and vcc, are a component. The value of its nodes when the chip has
%%%    settled is a function of the gates of its transistors and, for a
%%%    node that may float, of the values before:
%%%
%%%       V = not Gnd and (Vcc or (not Down and (Up or Old)))
%%%
%%%    Gnd is "there is a path of transistors that are on to gnd", Vcc the
%%%    same for vcc, Up for a pullup (or an input pin driven high), Down for
%%%    an input pin driven low and Old for a node that was high. The paths
%%%    are found by eliminating the nodes one by one, exact for any net.
%%%
%%%    This is the rule in chipsim.js (6502, 6800) except that Down, Up and
%%%    Old are tested in the order the nodes are found there.
%%% @end
-module(trasim_logic).

-export([components/2, eval/2]).
-export([shapes/2]).
-export_type([expr/0, component/0]).

-type node_id() :: non_neg_integer().
-type name() :: node_id()            %% value of the node
	      | {old,node_id()}      %% before
	      | {pin,node_id()}      %% what an input pin is driven to
	      | {tmp,integer()}.     %% local
-type expr() :: boolean() | name() | {'not',expr()} |
		{'and',[expr()]} | {'or',[expr()]}.
%% defs in order, a tmp is defined before it is used
-type component() :: #{ nodes => [node_id()], defs => [{name(),expr()}] }.

%% Pins are nodes that are driven from outside
-spec components(trasim_sim:net(), [node_id()]) -> [component()].
components(Net, Pins) ->
    Info = #{nodes := Nodes} = trasim_sim:info(Net),
    PinSet = maps:from_keys(Pins, true),
    UpSet = maps:from_keys(maps:get(pullup, Info), true),
    [component(Ns, Info#{ pins => PinSet, up => UpSet }) ||
	Ns <- partition(Nodes, Info, #{}, [])].

partition([N|Ns], Info, Seen, Acc) when is_map_key(N, Seen) ->
    partition(Ns, Info, Seen, Acc);
partition([N|Ns], Info, Seen, Acc) ->
    Seen1 = reach([N], Info, #{}),
    partition(Ns, Info, maps:merge(Seen, Seen1),
	      [lists:sort(maps:keys(Seen1))|Acc]);
partition([], _Info, _Seen, Acc) ->
    lists:reverse(Acc).

%% Components with the nodes numbered the same way when they look the
%% same, so that they can share a circuit. Instances are {Component,Map},
%% where map gives the real node of a node in the component.
-spec shapes(trasim_sim:net(), [node_id()]) ->
	  [{component(), #{ node_id() => node_id() }}].
shapes(Net, Pins) ->
    Info = #{nodes := Nodes} = trasim_sim:info(Net),
    PinSet = maps:from_keys(Pins, true),
    UpSet = maps:from_keys(maps:get(pullup, Info), true),
    [shape(Ns, Info#{ pins => PinSet, up => UpSet }) ||
	Ns <- partition(Nodes, Info, #{}, [])].

shape(Ns, Info=#{gnd:=Gnd,vcc:=Vcc,pins:=Pins,up:=Up}) ->
    InNs = maps:from_keys(Ns, true),
    Trans = [{G,A,B} || A <- Ns, {G,B} <- chans(A,Info), G =/= Gnd,
			A =/= B, not is_map_key(B,InNs) orelse A < B],
    Gates = lists:usort([G || {G,_,_} <- Trans, G =/= Vcc,
			      not is_map_key(G,InNs)]),
    Color0 = maps:from_list(
	       [{Gnd,gnd},{Vcc,vcc}] ++ [{G,gate} || G <- Gates] ++
		   [{N,{is_map_key(N,Up),is_map_key(N,Pins)}} || N <- Ns]),
    Color = refine(6, Trans, Color0),
    Order = fun(L) -> [N || {_,N} <- lists:sort([{maps:get(N,Color),N} ||
						    N <- L])] end,
    Local = lists:enumerate(Order(Ns) ++ Order(Gates)),
    LVcc = length(Local)+1,
    To = maps:from_list([{Gnd,0},{Vcc,LVcc}|[{N,I} || {I,N} <- Local]]),
    Chans = lists:foldl(
	      fun({G,A,B}, M) ->
		      [G1,A1,B1] = [maps:get(X,To) || X <- [G,A,B]],
		      push(A1, {G1,B1}, push(B1, {G1,A1}, M))
	      end, #{}, Trans),
    Sub = fun(Set) -> maps:from_list([{maps:get(N,To),true} ||
					 N <- Ns, is_map_key(N,Set)]) end,
    LInfo = #{ gnd => 0, vcc => LVcc, pins => Sub(Pins), up => Sub(Up),
	       chans => list_to_tuple([lists:sort(maps:get(I,Chans,[])) ||
					  I <- lists:seq(0,LVcc)]) },
    {component(lists:seq(1,length(Ns)), LInfo), maps:from_list(Local)}.

push(K, V, M) -> M#{ K => [V|maps:get(K,M,[])] }.

%% color nodes by what they are connected to
refine(0, _Trans, Color) -> Color;
refine(I, Trans, Color) ->
    C = fun(N) -> maps:get(N, Color) end,
    Use = lists:foldl(
	    fun({G,A,B}, M) ->
		    push(G, {g,lists:sort([C(A),C(B)])},
			 push(A, {c,C(G),C(B)}, push(B, {c,C(G),C(A)}, M)))
	    end, #{}, Trans),
    refine(I-1, Trans,
	   maps:map(fun(_,gnd) -> gnd;
		       (_,vcc) -> vcc;
		       (N,Old) ->
			    erlang:phash2({Old,lists:sort(maps:get(N,Use,[]))})
		    end, Color)).

reach([N|Ns], Info, Seen) when is_map_key(N, Seen) ->
    reach(Ns, Info, Seen);
reach([N|Ns], Info=#{gnd:=Gnd,vcc:=Vcc}, Seen) ->
    reach([M || {G,M} <- chans(N, Info), G =/= Gnd, M =/= Gnd, M =/= Vcc] ++ Ns,
	  Info, Seen#{ N => true });
reach([], _Info, Seen) ->
    Seen.

chans(N, #{chans := Chans}) -> element(N+1, Chans).

component(Ns, Info=#{gnd:=Gnd,vcc:=Vcc,pins:=Pins,up:=Up}) ->
    Gate = fun(G) when G =:= Vcc -> true; (G) when G =:= Gnd -> false;
	      (G) -> G end,
    To = fun(N, M) -> 'or'([Gate(G) || {G,M1} <- chans(N,Info), M1 =:= M]) end,
    HasPin = lists:any(fun(N) -> is_map_key(N, Pins) end, Ns),
    %% [Gnd,Up,Old] or [Gnd,Vcc,Down,Up,Old]
    Source =
	fun(N) ->
		Pin = is_map_key(N, Pins),
		U = if Pin -> {pin,N}; true -> is_map_key(N, Up) end,
		Old = if U =:= true -> false; true -> {old,N} end,
		if HasPin ->
			[To(N,Gnd), To(N,Vcc),
			 if Pin -> 'not'({pin,N}); true -> false end,
			 U, Old];
		   true ->
			[To(N,Gnd), 'or'([To(N,Vcc),U]), Old]
		end
	end,
    Src = maps:from_list([{N,Source(N)} || N <- Ns]),
    Edges = maps:from_list(
	      [{N, maps:from_list([{M,To(N,M)} ||
				      M <- lists:usort([M || {G,M} <- chans(N,Info),
							     G =/= Gnd, M =/= N,
							     M =/= Gnd, M =/= Vcc])])} ||
		  N <- Ns]),
    {Paths, _, Defs} = eliminate(Ns, Src, Edges, 1, []),
    Vs = [{N, value(maps:get(N, Paths))} || N <- Ns],
    #{ nodes => Ns, defs => inline(lists:reverse(Defs) ++ Vs) }.

%% put a tmp that is used once where it is used, remove unused
inline(Defs) ->
    Count = lists:foldl(fun({_,E}, M) -> count(E, M) end, #{}, Defs),
    inline(Defs, Count, #{}).

inline([{T={tmp,_},E}|Defs], Count, Env) ->
    case maps:get(T, Count, 0) of
	0 -> inline(Defs, Count, Env);
	1 -> inline(Defs, Count, Env#{ T => subst(E, Env) });
	_ -> [{T,subst(E,Env)}|inline(Defs, Count, Env)]
    end;
inline([{N,E}|Defs], Count, Env) ->
    [{N,subst(E,Env)}|inline(Defs, Count, Env)];
inline([], _, _) ->
    [].

count(T={tmp,_}, M) -> maps:update_with(T, fun(N) -> N+1 end, 1, M);
count({'not',E}, M) -> count(E, M);
count({Op,Es}, M) when Op =:= 'and'; Op =:= 'or' -> lists:foldl(fun count/2, M, Es);
count(_, M) -> M.

subst(T={tmp,_}, Env) -> maps:get(T, Env, T);
subst({'not',E}, Env) -> 'not'(subst(E, Env));
subst({'and',Es}, Env) -> 'and'([subst(E,Env) || E <- Es]);
subst({'or',Es}, Env) -> 'or'([subst(E,Env) || E <- Es]);
subst(E, _Env) -> E.

value([G,U,O]) ->
    'and'(['not'(G), 'or'([U,O])]);
value([G,V,D,U,O]) ->
    'and'(['not'(G), 'or'([V, 'and'(['not'(D), 'or'([U,O])])])]).

%% Remove the node with the fewest neighbours, connect these with each
%% other instead. When the paths from them are known, those from the
%% node follow.
eliminate([], _Src, _Edges, I, Defs) ->
    {#{}, I, Defs};
eliminate(Ns, Src, Edges, I, Defs) ->
    {_,N} = lists:min([{map_size(maps:get(N,Edges)),N} || N <- Ns]),
    Nbrs = maps:get(N, Edges),
    SrcN = maps:get(N, Src),
    {Src1, I1, Defs1} =
	maps:fold(
	  fun(M, C, {Src0,I0,Defs0}) ->
		  {L, I2, Defs2} =
		      name_all(['or'([B, 'and'([C,A])]) ||
				   {A,B} <- lists:zip(SrcN, maps:get(M,Src0))],
			       I0, Defs0),
		  {Src0#{ M => L }, I2, Defs2}
	  end, {Src,I,Defs}, Nbrs),
    Pairs = [{A,B} || A <- maps:keys(Nbrs), B <- maps:keys(Nbrs), A < B],
    Edges1 = maps:map(fun(_,Es) -> maps:remove(N, Es) end, maps:remove(N,Edges)),
    {Edges2, I3, Defs3} =
	lists:foldl(
	  fun({A,B}, {Es,I0,Defs0}) ->
		  EA = maps:get(A,Es), EB = maps:get(B,Es),
		  {[X], I2, Defs2} =
		      name_all(['or'([maps:get(B,EA,false),
				      'and'([maps:get(A,Nbrs),
					     maps:get(B,Nbrs)])])], I0, Defs0),
		  {Es#{ A => EA#{ B => X }, B => EB#{ A => X }}, I2, Defs2}
	  end, {Edges1,I1,Defs1}, Pairs),
    {Paths, I4, Defs4} =
	eliminate(lists:delete(N,Ns), Src1, Edges2, I3, Defs3),
    {PN, I5, Defs5} =
	name_all(['or'([S | ['and'([C, lists:nth(K, maps:get(M,Paths))]) ||
				{M,C} <- maps:to_list(Nbrs)]]) ||
		     {K,S} <- lists:enumerate(SrcN)], I4, Defs4),
    {Paths#{ N => PN }, I5, Defs5}.

%% a tmp for each expression that is more than a name
name_all([E|Es], I, Defs) ->
    {E1, I1, Defs1} =
	case is_tuple(E) andalso (element(1,E) =:= 'and' orelse
				  element(1,E) =:= 'or') of
	    true -> {{tmp,I}, I+1, [{{tmp,I},E}|Defs]};
	    false -> {E, I, Defs}
	end,
    {Es1, I2, Defs2} = name_all(Es, I1, Defs1),
    {[E1|Es1], I2, Defs2};
name_all([], I, Defs) ->
    {[], I, Defs}.

'not'(true) -> false;
'not'(false) -> true;
'not'({'not',E}) -> E;
'not'(E) -> {'not',E}.

'and'(Es) -> nary('and', true, false, Es).
'or'(Es) -> nary('or', false, true, Es).

nary(Op, Unit, Zero, Es) ->
    Es1 = lists:usort(lists:append([case E of
					{Op,L} -> L;
					_ -> [E]
				    end || E <- Es, E =/= Unit])),
    case lists:member(Zero, Es1) of
	true -> Zero;
	false ->
	    case Es1 of
		[] -> Unit;
		[E] -> E;
		_ -> {Op,Es1}
	    end
    end.

%% values of the nodes in a component, Get(Name) for the names in it
eval(#{defs := Defs}, Get) ->
    lists:foldl(fun({Name,E}, Env) -> Env#{ Name => eval(E, Env, Get) } end,
		#{}, Defs).

eval(E, _Env, _Get) when is_boolean(E) -> E;
eval({'not',E}, Env, Get) -> not eval(E, Env, Get);
eval({'and',Es}, Env, Get) -> lists:all(fun(E) -> eval(E,Env,Get) end, Es);
eval({'or',Es}, Env, Get) -> lists:any(fun(E) -> eval(E,Env,Get) end, Es);
eval({tmp,_}=T, Env, _Get) -> maps:get(T, Env);
eval(Name, _Env, Get) -> Get(Name).
