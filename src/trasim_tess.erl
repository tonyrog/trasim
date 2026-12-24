%%% @doc
%%%    Even-odd polygon to triangles, the same fill rule as epx:poly_draw.
%%%
%%%    The polygon is swept from vertex row to vertex row. In between two
%%%    rows the edges, sorted by x, are paired into trapezoids. A trapezoid
%%%    is extended over the following rows as long as it has the same two
%%%    edges. Polygons may have bridges to holes, touch and cross themselves.
%%% @end
-module(trasim_tess).

-export([trapezoids/1, edges/1]).

-type edge() :: {X0::number(),Y0::number(),X1::number(),Y1::number()}.
-type trapezoid() :: {Y0::number(), Xl0::number(), Xr0::number(),
		      Y1::number(), Xl1::number(), Xr1::number()}.

%% closed polygon [X0,Y0,X1,Y1...] => list of edges
-spec edges([number()]) -> [edge()].
edges([X,Y|Ds]) -> edges_(Ds, X, Y, X, Y);
edges([]) -> [].

edges_([X1,Y1|Ds], X0, Y0, Xs, Ys) ->
    [{X0,Y0,X1,Y1} | edges_(Ds, X1, Y1, Xs, Ys)];
edges_([], X0, Y0, Xs, Ys) ->
    [{X0,Y0,Xs,Ys}].

-spec trapezoids([number()]) -> [trapezoid()].
trapezoids(Ds) ->
    %% edges going down, sorted on the upper y
    Es = lists:keysort(2, [if Y0 < Y1 -> E; true -> {X1,Y1,X0,Y0} end ||
			      E={X0,Y0,X1,Y1} <- edges(Ds), Y0 /= Y1]),
    Ys = lists:usort(lists:append([[Y0,Y1] || {_,Y0,_,Y1} <- Es])),
    sweep(Ys, Es, [], #{}, []).

sweep([Y0|Ys=[Y1|_]], Es, Active, Open, Acc) ->
    {New, Es1} = lists:splitwith(fun({_,Y,_,_}) -> Y =< Y0 end, Es),
    Active1 = New ++ [E || E={_,_,_,Y} <- Active, Y > Y0],
    {Open1, Acc1} = slab(Y0, Y1, Active1, Open, Acc),
    sweep(Ys, Es1, Active1, Open1, Acc1);
sweep([Y], _Es, _Active, Open, Acc) ->
    close(Open, Y, Acc);
sweep([], _Es, _Active, _Open, Acc) ->
    Acc.

%% no edge starts or ends inside the band, but edges may cross
slab(Y0, Y1, Active, Open, Acc) ->
    Ym = (Y0+Y1)/2,
    Sorted = [E || {_,E} <- lists:sort([{edge_x(E,Ym),E} || E <- Active])],
    case crossing(Sorted, Y0, Y1) of
	false ->
	    Pairs = pairs(Sorted),
	    Now = maps:from_list([{P,Y0} || P <- Pairs]),
	    Acc1 = close(maps:without(Pairs, Open), Y0, Acc),
	    {maps:merge(Now, maps:with(Pairs, Open)), Acc1};
	Yc ->
	    {Open1, Acc1} = slab(Y0, Yc, Active, Open, Acc),
	    slab(Yc, Y1, Active, Open1, Acc1)
    end.

pairs([E,E|Es]) -> pairs(Es);  %% empty
pairs([L,R|Es]) -> [{L,R}|pairs(Es)];
pairs(_) -> [].

close(Open, Y1, Acc) ->
    maps:fold(
      fun({L,R}, Y0, Acc1) ->
	      [{Y0,edge_x(L,Y0),edge_x(R,Y0),Y1,edge_x(L,Y1),edge_x(R,Y1)}|Acc1]
      end, Acc, Open).

%% y where two neighbours cross well inside the band, or false
crossing([A|Es=[B|_]], Y0, Y1) ->
    D0 = edge_x(B,Y0) - edge_x(A,Y0),
    D1 = edge_x(B,Y1) - edge_x(A,Y1),
    if D0*D1 < 0 ->
	    Yc = Y0 + (Y1-Y0)*D0/(D0-D1),
	    if Yc - Y0 > 1.0e-3, Y1 - Yc > 1.0e-3 -> Yc;
	       true -> crossing(Es, Y0, Y1)
	    end;
       true ->
	    crossing(Es, Y0, Y1)
    end;
crossing(_, _, _) ->
    false.

%% exact in the end points
edge_x({X0,Y0,_,_}, Y) when Y == Y0 -> X0;
edge_x({_,_,X1,Y1}, Y) when Y == Y1 -> X1;
edge_x({X,_,X,_}, _) -> X;
edge_x({X0,Y0,X1,Y1}, Y) -> X0 + (Y-Y0)*(X1-X0)/(Y1-Y0).
