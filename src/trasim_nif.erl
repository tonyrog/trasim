%%% @doc
%%%    The inner loop of trasim_sim in C, see c_src/trasim_nif.c
%%% @end
-module(trasim_nif).

-export([loaded/0]).
-export([create/8, set/2, recalc/2, bits/2, save/1, restore/3]).
-on_load(init/0).

-define(nif_stub, erlang:nif_error({nif_not_loaded,?MODULE,?LINE})).

%% trasim_sim does without, so the module is loaded anyway
init() ->
    case code:priv_dir(trasim) of
	{error,_} -> ok;
	Dir ->
	    case erlang:load_nif(filename:join(Dir, "trasim_nif"), 0) of
		ok -> ok;
		{error,_} -> ok
	    end
    end.

loaded() ->
    try bits(make_ref(), []) of
	_ -> true
    catch
	error:badarg -> true;
	error:_ -> false
    end.

create(_Size, _Gnd, _Vcc, _Largest, _GateIx, _Gate, _ChanIx, _Chan) ->
    ?nif_stub.
set(_Sim, _Inputs) -> ?nif_stub.
recalc(_Sim, _Nodes) -> ?nif_stub.
bits(_Sim, _Nodes) -> ?nif_stub.
save(_Sim) -> ?nif_stub.
restore(_Sim, _States, _Pulls) -> ?nif_stub.
