%%% @doc
%%%    The 6502 as a varp formula, and proofs about instructions.
%%%
%%%    trasim_varp:write_circuits("6502", "6502_chip.varp")
%%%        a circuit for each kind of transistor group
%%%    trasim_varp:write_system("varp")
%%%        the chip as a transition system, 6502_system.varp
%%%    trasim_varp:prove(adc)
%%%        write 6502_adc.varp and let varp prove it. See specs/0
%%%    trasim_varp:prove_all()
%%%        all of them, about the same system
%%%
%%%    A step of the system is the chip settling after an input was changed.
%%%    V(n,t) is node n after step t, P(n,t) what input pin n is driven to.
%%%    Time 0 is when the opcode is on the data bus. A clock cycle is 3
%%%    steps: clk0 up, clk0 down and new data on the bus.
%%%
%%%    A proof is about the model in trasim_logic, for every state at time
%%%    0 where the nodes listed in the file (the control logic, about to
%%%    execute the instruction) have the given values. Those are the nodes
%%%    that are the same in all of a number of simulated runs, with random
%%%    registers, flags and addresses. All other nodes are free.
%%%
%%%    The simulation settles in some order. A node that is cut off at
%%%    the same time as its source changes keeps the old value or gets the
%%%    new value of the source, or 1 if the source is precharged. R(n,t) is
%%%    any of these for nodes that are not gates, a gate keeps the old.
%%%    A latch is a loop of groups, and stays as it was when that is still
%%%    a solution. Without knowing the control signals most of the chip is
%%%    one loop, latches/3 finds those there are in the simulated runs of
%%%    all instructions in specs/0. The rule is for all of them in every
%%%    step, and is also compared with the simulation.
%%%    A node between transistors in series may be changed by a glitch and
%%%    is always free when it floats, its charge never reaches the gate of
%%%    a transistor. The model is compared with the simulated runs, and
%%%    with random programs by check/2.
%%% @end
-module(trasim_varp).

-export([write_circuits/2]).
-export([write_system/1]).
-export([prove/1, prove/2, prove_all/0, prove_all/1, specs/0]).
-export([check/2]).

-define(SAMPLES, 160).
-define(CYCLES, 4).      %% simulated after time 0
-define(VARP_TIMEOUT, 60).

-define(DB, [db0,db1,db2,db3,db4,db5,db6,db7]).
-define(PINS, [clk0,res,rdy,so,irq,nmi|?DB]).

%%
%% What the instructions do. A0,X0.. are the registers before and A1,X1..
%% after, CF,ZF,NF and VF are flags, M the operand. PC is the address of the
%% opcode. Registers and flags that are not mentioned do not change.
%%
%%   {Bytes, [{Register,varp formula}]}
%%
specs() ->
    NZ = fun(R) -> [{'N', "NF1 <-> "++R++"[7]"}, {'Z', "ZF1 <-> ("++R++" == 0)"}] end,
    #{ lda => {[16#a9,operand], [{'A',"A1 == M"}] ++ NZ("A1")},
       'and' => {[16#29,operand], [{'A',"A1 == (A0 & M)"}] ++ NZ("A1")},
       ora => {[16#09,operand], [{'A',"A1 == (A0 | M)"}] ++ NZ("A1")},
       eor => {[16#49,operand], [{'A',"A1 == (A0 ^ M)"}] ++ NZ("A1")},
       adc => {[16#69,operand],
	       [{'A', "A1 + 256*CF1 == A0 + M + CF0"}, {'C', "true"},
		{'V', "VF1 <-> ((A0[7] <-> M[7]) && !(A1[7] <-> A0[7]))"}] ++
		   NZ("A1")},
       sbc => {[16#e9,operand],
	       [{'A', "A1 + 256*CF1 + M == A0 + 255 + CF0"}, {'C', "true"},
		{'V', "VF1 <-> (!(A0[7] <-> M[7]) && !(A1[7] <-> A0[7]))"}] ++
		   NZ("A1")},
       cmp => {[16#c9,operand],
	       [{'C', "CF1 <-> (A0 >= M)"}, {'Z', "ZF1 <-> (A0 == M)"},
		{'N', "NF1 <-> DIFF[7]"}]},
       inx => {[16#e8], [{'X', "X1 == ((X0 == 255) ? 0 : X0 + 1)"}] ++ NZ("X1")},
       dey => {[16#88], [{'Y', "Y1 == ((Y0 == 0) ? 255 : Y0 - 1)"}] ++ NZ("Y1")},
       tax => {[16#aa], [{'X', "X1 == A0"}] ++ NZ("X1")},
       asl => {[16#0a], [{'A', "A1 + 256*CF1 == 2*A0"}, {'C', "true"}] ++ NZ("A1")},
       sec => {[16#38], [{'C', "CF1"}]}
     }.

regs() ->
    [{'A',a},{'X',x},{'Y',y},{'S',s}].
flags() ->
    [{'C',p0},{'Z',p1},{'I',p2},{'D',p3},{'V',p6},{'N',p7}].

%%
%% Circuits
%%

write_circuits(CpuName, File) ->
    Cpu = trasim:load_cpu(CpuName),
    {Circuits, _} = circuits(Cpu),
    file:write_file(File, circuits_text(CpuName, Circuits)).

%% {[{Name,Text,Count}], [{Name,Ins,Outs}]}
circuits(Cpu) ->
    Names = trasim:cpu_names(Cpu),
    Pins = [maps:get(P, Names) || P <- ?PINS],
    Shapes = trasim_logic:shapes(trasim_chip:net(Cpu), Pins),
    Bodies = [begin
		  {Ins, Outs, Text} = body(Comp),
		  {Text, Comp, global(Ins, Map), global(Outs, Map)}
	      end || {Comp,Map} <- Shapes],
    Count = lists:foldl(fun({T,_,_,_}, M) ->
				maps:update_with(T, fun(N) -> N+1 end, 1, M)
			end, #{}, Bodies),
    Comps = maps:from_list([{T,C} || {T,C,_,_} <- Bodies]),
    Sorted = lists:sort([{-N,byte_size(T),T} || {T,N} <- maps:to_list(Count)]),
    Named = [{T,circuit_name(I, maps:get(T,Comps)),-N} ||
		{I,{N,_,T}} <- lists:enumerate(Sorted)],
    ByText = maps:from_list([{T,Name} || {T,Name,_} <- Named]),
    {[{Name,T,N} || {T,Name,N} <- Named],
     [{maps:get(T,ByText),Ins,Outs} || {T,_,Ins,Outs} <- Bodies]}.

global(Names, Map) ->
    [case Name of
	 {Type,N} -> {Type,maps:get(N,Map)};
	 N -> maps:get(N,Map)
     end || Name <- Names].

circuit_name(I, #{defs := [{1,{'not',G}}]}) when is_integer(G) ->
    "inv_"++integer_to_list(I);
circuit_name(I, #{defs := [{1,{'not',{'or',Gs}}}]}) ->
    "nor"++integer_to_list(length(Gs))++"_"++integer_to_list(I);
circuit_name(I, #{nodes := Ns}) ->
    "group"++integer_to_list(length(Ns))++"_"++integer_to_list(I).

%% parameters and body, the text is the same for groups with one circuit
body(#{nodes := Ns, defs := Defs}) ->
    Used = lists:usort(lists:append([used(E) || {_,E} <- Defs])),
    Ins = [N || N <- Used, not lists:member(N, Ns)],
    Text = ["(in ", lists:join(", ", [name(N) || N <- Ins]),
	    "; out ", lists:join(", ", [name(N) || N <- Ns]), ")\n{\n",
	    [["    ",name(N)," = ",expr(E),";\n"] || {N,E} <- Defs], "}\n"],
    Text1 = case Ins of
		[] -> string:replace(Text, "in ; ", "");
		_ -> Text
	    end,
    {Ins, Ns, iolist_to_binary(Text1)}.

used({tmp,_}) -> [];
used({Op,Es}) when Op =:= 'and'; Op =:= 'or' -> lists:append([used(E) || E <- Es]);
used({'not',E}) -> used(E);
used(E) when is_boolean(E) -> [];
used(Name) -> [Name].

name({old,N}) -> ["o",integer_to_list(N)];
name({pin,N}) -> ["p",integer_to_list(N)];
name({tmp,N}) -> ["w",integer_to_list(N)];
name(N) -> ["n",integer_to_list(N)].

expr(true) -> "true";
expr(false) -> "false";
expr({'not',E}) -> ["!",expr(E)];
expr({'and',Es}) -> ["(",lists:join(" && ",[expr(E) || E <- Es]),")"];
expr({'or',Es}) -> ["(",lists:join(" || ",[expr(E) || E <- Es]),")"];
expr(Name) -> name(Name).

circuits_text(CpuName, Circuits) ->
    ["// ", CpuName, ", generated by trasim_varp. A circuit is a group of\n"
     "// nodes connected by transistors. n is a node (out) or the gate of a\n"
     "// transistor (in), o a node before, p what a pin is driven to\n\n",
     [["// ", integer_to_list(N), " of these\n",
       "circuit ", Name, Text, "\n"] || {Name,Text,N} <- Circuits]].

%%
%% Proofs
%%

prove(Spec) -> prove(Spec, #{}).

%% Opts:
%%   dir => string()       for the files, default "."
%%   goal => string()      varp formula to prove instead of the spec
%%   samples => integer()
-spec prove(atom(), map()) -> {proved | counterexample | unknown, map()}.
prove(Spec, Opts) ->
    {ok, M} = model(Opts),
    prove(Spec, Opts, M).

prove_all() -> prove_all(#{}).

-spec prove_all(map()) -> [{atom(), {proved | counterexample | unknown, map()}}].
prove_all(Opts) ->
    {ok, M} = model(Opts),
    %% each is two varp
    lists:append([pmap(fun(Spec) -> {Spec, prove(Spec, Opts, M)} end, Part) ||
		     Part <- parts(maps:keys(specs()), 2)]).

%% circuits in 6502_chip.varp and the system in 6502_system.varp
write_system(Dir) ->
    {ok, #{ latches := Latches }} = model(#{ dir => Dir }),
    {ok, length(Latches)}.

%% The same for every proof. The files are written
model(Opts) ->
    Cpu = trasim:load_cpu("6502"),
    Names = trasim:cpu_names(Cpu),
    {Circuits, Insts} = circuits(Cpu),
    Comps = trasim_logic:components(trasim_chip:net(Cpu),
				    [maps:get(P,Names) || P <- ?PINS]),
    Racy = races(Cpu),
    Latches = latches(Cpu, Comps, maps:get(samples, Opts, ?SAMPLES)),
    ByNode = maps:from_list([{N,Name} || {Name,N} <- maps:to_list(Names)]),
    System = iolist_to_binary(system_text(Insts, Racy, Latches, ByNode)),
    Dir = maps:get(dir, Opts, "."),
    ok = file:write_file(filename:join(Dir, "6502_chip.varp"),
			 circuits_text("6502", Circuits)),
    ok = file:write_file(filename:join(Dir, "6502_system.varp"), System),
    {ok, #{ cpu => Cpu, comps => Comps, racy => Racy, latches => Latches,
	    system => System }}.

prove(Spec, Opts, #{ cpu := Cpu, comps := Comps, racy := Racy,
		     latches := Latches, system := System }) ->
    {Bytes, Effect} = maps:get(Spec, specs()),
    Runs = simulate(Cpu, Bytes, maps:get(samples, Opts, ?SAMPLES)),
    case maps:keys(differ(Comps, Runs, Racy,
			  lists:duplicate(3*?CYCLES, Latches))) of
	[] -> ok;
	Missed -> error({model_differs_from_simulation, Missed})
    end,
    Changed = [R || {R,_} <- Effect],
    T = finish_time(Bytes),
    Goal = maps:get(goal, Opts, goal(Bytes, Effect, Changed)),
    Dir = maps:get(dir, Opts, "."),
    Base = filename:join(Dir, "6502_"++atom_to_list(Spec)),
    Text = proof_text(Spec, Bytes, System, trasim:cpu_names(Cpu), Runs, T),
    ok = file:write_file(Base++".varp", [Text, "\n!(", Goal, ")\n"]),
    ok = file:write_file(Base++"_holds.varp", [Text, "\n(", Goal, ")\n"]),
    Info = #{ file => Base++".varp", time => T, runs => length(Runs),
	      latches => length(Latches) },
    %% the second is to see that the assumptions are not a contradiction
    case list_to_tuple(pmap(fun(File) -> varp(Dir, File) end,
			    [Base++".varp", Base++"_holds.varp"])) of
	{unsat, sat} -> {proved, Info};
	{sat, _} -> {counterexample, Info};
	Other -> {unknown, Info#{ varp => Other }}
    end.

varp(Dir, File) ->
    Cmd = lists:concat(["varp --lib '", Dir, "' --timeout ", ?VARP_TIMEOUT,
			" --print dimacs sat bj '", File, "'"]),
    Out = os:cmd(Cmd),
    case re:run(Out, "^% ([0-9]+)\\s*$", [multiline,{capture,[1],list}]) of
	{match,["0"]} -> unsat;
	{match,["1"]} -> sat;
	_ -> {varp, lists:sublist(Out, 500)}
    end.

goal(Bytes, Effect, Changed) ->
    Same = [[atom_to_list(R),F,"1 ",Op," ",atom_to_list(R),F,"0"] ||
	       {L,F,Op} <- [{regs(),"","=="},{flags(),"F","<->"}],
	       {R,_} <- L, not lists:member(R, Changed)],
    lists:join(" &&\n  ", [["(",F,")"] || F <- [F || {_,F} <- Effect] ++ Same ++
						 ["ADDR1 == PC + 1 || PC == 65535",
						  "ADDR2 == PC + " ++ integer_to_list(length(Bytes)) ++
						      " || PC >= 65534"]]).

%% Run the instruction from many states: [{[State0..], [Pins0..], M}]
%% where State is a binary with the nodes and Pins what drives them
simulate(Cpu, Bytes, N) ->
    rand:seed(exsss, {6502, N, hd(Bytes)}),
    {Mem, Targets} = program(Bytes, N),
    lists:append(
      pmap(fun(Part=[{Addr,_,_}|_]) ->
		   C = trasim_chip:new(Cpu, #{ program => Mem, start => Addr }),
		   run_all(Part, C, [])
	   end, parts(Targets, N div 3 + 1))).

run_all([{_,Addr,M}|Ts], C, Acc) ->
    C1 = run_to(Addr, C, 200),
    Sim = trasim_chip:sim(C1),
    S0 = trasim_sim:save(Sim),
    Saved = settle(?CYCLES, C1, Sim, [S0]),
    trasim_sim:restore(Sim, S0),
    {States, Pins} = lists:unzip(Saved),
    run_all(Ts, C1, [{States,Pins,M}|Acc]);
run_all([], _C, Acc) ->
    lists:reverse(Acc).

run_to(Addr, C, N) when N > 0 ->
    C1 = trasim_chip:step_instruction(C),
    case trasim_chip:bits(C1, ab) of
	Addr -> C1;
	_ -> run_to(Addr, C1, N-1)
    end.

settle(0, _C, _Sim, Acc) -> lists:reverse(Acc);
settle(I, C, Sim, Acc) ->
    Clk = trasim_chip:node_id(C, clk0),
    trasim_sim:set(Sim, [{Clk,1}]), S1 = trasim_sim:save(Sim),
    trasim_sim:set(Sim, [{Clk,0}]), S2 = trasim_sim:save(Sim),
    1 = trasim_chip:bit(C, rw),
    D = trasim_chip:peek(C, trasim_chip:bits(C, ab)),
    trasim_sim:set(Sim, [{trasim_chip:node_id(C,P), (D bsr K) band 1} ||
			    {K,P} <- lists:enumerate(0,?DB)]),
    settle(I-1, C, Sim, [trasim_sim:save(Sim),S2,S1|Acc]).

%% Pieces of code at random addresses, each sets the registers and flags
%% at random (decimal mode off) and has the instruction after a nop
program(Bytes, N) ->
    Size = (16#ff00 - 16#200) div N,
    Slots = [P || {_,P} <- lists:sort([{rand:uniform(),P} ||
					  P <- lists:seq(0,N-1)])],
    Addrs = [16#200 + P*Size + rand:uniform(Size-32) || P <- Slots],
    Byte = fun() -> rand:uniform(256)-1 end,
    {Mem, Targets} =
	lists:foldl(
	  fun({Addr,Next}, {Mem0,Ts}) ->
		  M = Byte(),
		  Regs = lists:append(
			   [L || {_,L} <- lists:sort(
					    [{rand:uniform(),L} ||
						L <- [[16#a9,Byte()],[16#a2,Byte()],
						      [16#a0,Byte()]]])]),
		  Extra = lists:nth(rand:uniform(5),
				    [[],[16#c9,Byte()],[16#69,Byte()],
				     [16#e8],[16#0a]]),
		  Pre = [16#a2,Byte(),16#9a,                   %% ldx #, txs
			 16#a9,Byte() band 16#f7,16#48] ++     %% lda #, pha
		      Regs ++ Extra ++ [16#28,16#ea],          %% plp, nop
		  Code = Pre ++ [if B =:= operand -> M; true -> B end || B <- Bytes]
		      ++ [16#ea,16#ea,16#4c,Next band 255,Next bsr 8],
		  {maps:merge(Mem0, maps:from_list(lists:enumerate(Addr,Code))),
		   [{Addr,Addr+length(Pre),M}|Ts]}
	  end, {#{},[]}, lists:zip(Addrs, tl(Addrs) ++ [hd(Addrs)])),
    {list_to_binary([maps:get(A,Mem,0) || A <- lists:seq(0,65535-6)]),
     lists:reverse(Targets)}.

%% Run a random program and return the nodes that are not as in the model
%% at some time, [] is what we want
-spec check(Steps::integer(), Seed::integer()) -> [integer()].
check(Steps, Seed) ->
    rand:seed(exsss, {6502,Steps,Seed}),
    Cpu = trasim:load_cpu("6502"),
    Names = trasim:cpu_names(Cpu),
    Comps = trasim_logic:components(trasim_chip:net(Cpu),
				    [maps:get(P,Names) || P <- ?PINS]),
    C = trasim_chip:new(Cpu, #{ program => rand:bytes(65530),
				start => 16#200 + rand:uniform(16#f000) }),
    Bad = check(Steps, C, trasim_chip:sim(C), Comps,
		{races(Cpu),latches(Cpu, Comps, ?SAMPLES)}, #{}),
    lists:sort(maps:keys(Bad)).

check(0, _C, _Sim, _Comps, _Racy, Bad) -> Bad;
check(I, C, Sim, Comps, {Racy,Loops}, Bad) ->
    Clk = trasim_chip:bit(C, clk0),
    Before = trasim_sim:save(Sim),
    C1 = trasim_chip:step(C),
    After = {_,Pins} = trasim_sim:save(Sim),
    trasim_sim:restore(Sim, Before),
    trasim_sim:set(Sim, [{trasim_chip:node_id(C,clk0),1-Clk}]),
    Edge = trasim_sim:save(Sim),
    trasim_sim:restore(Sim, After),
    %% the data bus is read when the clock goes down
    Saved = [Before,Edge] ++ [{S,Pins} || Clk =:= 1, {S,_} <- [After]],
    {States, PinsList} = lists:unzip(Saved),
    check(I-1, C1, Sim, Comps, {Racy,Loops},
	  differ_(Comps, States, tl(PinsList), Racy, [Loops,Loops], Bad)).

%% When may a node that floats have another value than it had: always, or
%% the value of the other side of a transistor {Gate,Other} turned off
-spec races(term()) ->
	  #{ integer() => always | [{integer(),integer()|boolean()}] }.
races(Cpu) ->
    #{nodes := Ns, chans := Chans, pullup := Up, gnd := Gnd, vcc := Vcc} =
	trasim_sim:info(trasim_chip:net(Cpu)),
    Strong = maps:from_keys([Gnd,Vcc|Up], true),
    IsGate = maps:from_keys([G || N <- Ns, {G,_} <- element(N+1,Chans)], true),
    maps:from_list(
      [{N, case seen([N], Chans, Strong, IsGate, #{}) of
	       false -> always;
	       true -> lists:usort(
			 lists:append(
			   [if M =:= Gnd -> [{G,false}];
			       M =:= Vcc -> [{G,true}];
			       true ->
				    %% may be high for a moment first
				    [{G,true} || {_,V} <- element(M+1,Chans),
						 V =:= Vcc] ++ [{G,M}]
			    end || {G,M} <- element(N+1,Chans),
				   G =/= Gnd, G =/= Vcc]))
	   end} || N <- Ns, not is_map_key(N, IsGate)]).

%% Can the charge on a node turn a transistor on? Not when it meets gnd,
%% vcc or a pullup before it comes to a gate
seen([N|Ns], Chans, Strong, IsGate, Done)
  when is_map_key(N, Done); is_map_key(N, Strong) ->
    seen(Ns, Chans, Strong, IsGate, Done);
seen([N|_], _Chans, _Strong, IsGate, _Done) when is_map_key(N, IsGate) ->
    true;
seen([N|Ns], Chans, Strong, IsGate, Done) ->
    seen([M || {_,M} <- element(N+1,Chans)] ++ Ns, Chans, Strong, IsGate,
	 Done#{ N => true });
seen([], _Chans, _Strong, _IsGate, _Done) ->
    false.

%% Nodes that control each other through gates when the nodes in Const
%% have the given values, and their groups: [{Nodes,Components}]
loops(Comps, Const) ->
    G = digraph:new(),
    [digraph:add_vertex(G, N) || #{nodes := Ns} <- Comps, N <- Ns],
    [[digraph:add_edge(G, U, N) || U <- Used, U =/= N] ||
	C <- Comps, {N,Used} <- live(C, Const)],
    Loops = digraph_utils:cyclic_strong_components(G),
    digraph:delete(G),
    Of = maps:from_list([{N,I} || {I,#{nodes := Ns}} <- lists:enumerate(Comps),
				  N <- Ns]),
    Tuple = list_to_tuple(Comps),
    [{lists:sort(L), [element(I,Tuple) ||
			 I <- lists:usort([maps:get(N,Of) || N <- L])]} ||
	L <- Loops].

%% The loops at any time in the simulated runs of any instruction, where the
%% nodes that are the same in all runs of it have that value
latches(Cpu, Comps, Samples) ->
    lists:usort(
      lists:append(
	[begin
	     Runs = simulate(Cpu, Bytes, Samples),
	     lists:append(
	       pmap(fun(I) ->
			    Same = constant([lists:nth(I,States) ||
						{States,_,_} <- Runs]),
			    loops(Comps, maps:from_list([{N,V =:= 1} ||
							    {N,V} <- Same]))
		    end, lists:seq(2, 3*?CYCLES+1)))
	 end || {Bytes,_} <- maps:values(specs())])).

%% The gates that each node depends on, U when the node is not known if
%% U is not, as the values in Const are only what they should be
live(#{nodes := Ns, defs := Defs}, Const) ->
    Gates = lists:usort([U || {_,E} <- Defs, U <- used(E), is_integer(U)]),
    {Known, Free} = lists:partition(fun(U) -> is_map_key(U, Const) end, Gates),
    Edges = [{N,U} || Us <- [Free | [[U] || U <- Known]],
		      Env <- [env(Defs, maps:without(Us, Const))],
		      N <- Ns, U <- element(2, maps:get(N, Env)),
		      lists:member(U, Us)],
    maps:to_list(maps:groups_from_list(fun({N,_}) -> N end,
				       fun({_,U}) -> U end, Edges)).

%% #{ Name => {true|false|unknown, Gates} }
env(Defs, Const) ->
    lists:foldl(
      fun({N,E}, Env) ->
	      case known(E, Const, Env) of
		  V when is_boolean(V) -> Env#{ N => {V,[]} };
		  E1 -> Env#{ N => {unknown, lists:usort(depend(E1, Env))} }
	      end
      end, #{}, Defs).

depend(T={tmp,_}, Env) -> element(2, maps:get(T, Env));
depend({'not',E}, Env) -> depend(E, Env);
depend({Op,Es}, Env) when Op =:= 'and'; Op =:= 'or' ->
    lists:append([depend(E, Env) || E <- Es]);
depend(N, _Env) when is_integer(N) -> [N];
depend(_, _Env) -> [].

known({'not',E}, C, Env) ->
    case known(E, C, Env) of
	V when is_boolean(V) -> not V;
	E1 -> {'not',E1}
    end;
known({Op,Es}, C, Env) when Op =:= 'and'; Op =:= 'or' ->
    Stop = Op =:= 'or',
    Es1 = [E || E <- [known(E,C,Env) || E <- Es], E =/= not Stop],
    case lists:member(Stop, Es1) of
	true -> Stop;
	false when Es1 =:= [] -> not Stop;
	false -> {Op,Es1}
    end;
known(T={tmp,_}, _C, Env) ->
    case maps:get(T, Env) of
	{unknown,_} -> T;
	{V,_} -> V
    end;
known(N, C, _Env) when is_integer(N) -> maps:get(N, C, N);
known(E, _C, _Env) -> E.

%% nodes where the model and the simulation are not the same
differ(Comps, Runs, Racy, Loops) ->
    N = max(1, length(Runs) div 3 + 1),
    Bad = pmap(fun(Part) ->
		       lists:foldl(
			 fun({States,Pins,_}, Acc) ->
				 differ_(Comps, States, tl(Pins), Racy, Loops, Acc)
			 end, #{}, Part)
	       end, parts(Runs, N)),
    lists:foldl(fun maps:merge/2, #{}, Bad).

pmap(F, L) ->
    Self = self(),
    Pids = [spawn_link(fun() -> Self ! {self(), F(X)} end) || X <- L],
    [receive {Pid,Y} -> Y end || Pid <- Pids].

parts(L, N) when length(L) > N ->
    {A,B} = lists:split(N, L),
    [A|parts(B, N)];
parts(L, _) -> [L].

differ_(Comps, [Old|States=[New|_]], [Pin|Pins], Racy, [Loops|LoopsT], Acc) ->
    Get = fun({old,N}) ->
		  Gates = maps:get(N, Racy, []),
		  case Gates =:= always orelse
		      lists:any(
			fun({G,M}) ->
				V = if is_boolean(M) -> M;
				       true -> binary:at(New,M) =:= 1
				    end,
				binary:at(Old,G) > binary:at(New,G) andalso
				    V =:= (binary:at(New,N) =:= 1)
			end, Gates) of
		      true -> binary:at(New,N) =:= 1;
		      false -> binary:at(Old,N) =:= 1
		  end;
	     ({pin,N}) -> binary:at(Pin,N) =:= 1;
	     (N) -> binary:at(New,N) =:= 1
	  end,
    Acc1 = lists:foldl(
	     fun(Comp = #{nodes := Ns}, A) ->
		     Env = trasim_logic:eval(Comp, Get),
		     lists:foldl(
		       fun(N, A1) ->
			       case maps:get(N,Env) =:= (binary:at(New,N) =:= 1) of
				   true -> A1;
				   false -> A1#{ N => true }
			       end
		       end, A, Ns)
	     end, Acc, Comps),
    Is = fun(N, S) -> binary:at(S,N) =:= 1 end,
    Acc2 = lists:foldl(
	     fun({Ns,Cs}, A) ->
		     InLoop = maps:from_keys(Ns, true),
		     Get1 = fun(N) when is_map_key(N,InLoop) -> Is(N,Old);
			       (Name) -> Get(Name)
			    end,
		     Stay = lists:all(
			      fun(C=#{nodes := CNs}) ->
				      Env = trasim_logic:eval(C, Get1),
				      lists:all(fun(N) ->
							not is_map_key(N,InLoop)
							    orelse maps:get(N,Env) =:= Is(N,Old)
						end, CNs)
			      end, Cs),
		     Moved = [N || Stay, N <- Ns, Is(N,Old) =/= Is(N,New)],
		     maps:merge(A, maps:from_keys(Moved, true))
	     end, Acc1, Loops),
    differ_(Comps, States, Pins, Racy, LoopsT, Acc2);
differ_(_, _, [], _Racy, _Loops, Acc) ->
    Acc.

%% The registers do not all change at the same time. Take the time when
%% the opcode after the next is on the bus: all is written by then, and
%% the nop that follows changes nothing
finish_time(Bytes) ->
    3*max(2,length(Bytes)) + 3.

proof_text(Spec, Bytes, System, Names, Runs, T) ->
    Node = fun(Name) -> maps:get(Name, Names) end,
    ByNode = maps:from_list([{N,Name} || {Name,N} <- maps:to_list(Names)]),
    {AllStates, AllPins, _} = lists:unzip3(Runs),
    Init = constant([hd(S) || S <- AllStates]),
    %% these are to be free, decimal mode is off
    [] = [B || {B,N} <- maps:to_list(Names), is_map_key(N, maps:from_list(Init)),
	       lists:member(B, [p0,p1,p2,p6,p7] ++
				[list_to_atom(lists:concat([R,K])) ||
				    {R,L} <- [{a,7},{x,7},{y,7},{s,7},{ab,15}],
				    K <- lists:seq(0,L)])],
    PinIds = [{P,Node(P)} || P <- ?PINS],
    Operand = lists:member(operand, Bytes),
    Fetch = 3*max(2,length(Bytes)),
    ["import \"6502_chip.varp\";\n\n"
     "declare M:8, PC:16, ADDR1:16, ADDR2:16, DIFF:8;\n",
     [["declare ",atom_to_list(R),"0:8, ",atom_to_list(R),"1:8;\n"] ||
	 {R,_} <- regs()],
     "\n// the same in all proofs, 6502_system.varp\n", System,
     "\n// ", atom_to_list(Spec), "\n\n",
     "chip_init(0) && ([A s=1..", integer_to_list(T), "] chip_next(s)) &&\n",
     "\n// input pins, up(1) and down(2). The data bus is free where it\n"
     "// was not the same in all runs\n",
     [begin
	  Vs = lists:usort([binary:at(lists:nth(I+1,Ps),N) || Ps <- AllPins]),
	  IsOp = Operand andalso lists:member(P,?DB) andalso I >= 3 andalso I < 6,
	  case Vs of
	      [1] when not IsOp -> io_lib:format("(P(~w,~w)) &&\n", [N,I]);
	      [2] when not IsOp -> io_lib:format("(!P(~w,~w)) &&\n", [N,I]);
	      _ -> io_lib:format("// ~s free at ~w\n", [P,I])
	  end
      end || I <- lists:seq(0,T), {P,N} <- PinIds],
     "\n// the data bus is driven until next time it is read\n",
     [io_lib:format("(P(~w,~w) <-> P(~w,~w)) &&\n", [Node(P),I,Node(P),I-1]) ||
	 I <- lists:seq(1,T), I rem 3 =/= 0, P <- ?DB],
     "\n\n// ", integer_to_list(length(Init)), " nodes at time 0\n",
     [["(", case V of 1 -> ""; 0 -> "!" end, "V(", integer_to_list(N), ",0)) &&",
       case maps:find(N, ByNode) of
	   {ok,Name} -> [" // ", atom_to_list(Name), "\n"];
	   error -> "\n"
       end] || {N,V} <- Init],
     "\n// registers before and after\n",
     [[bits_text([atom_to_list(R),"0"], Pre, 8, 0, Names),
       bits_text([atom_to_list(R),"1"], Pre, 8, T, Names)] || {R,Pre} <- regs()],
     [io_lib:format("(~sF0 <-> V(~w,0)) && (~sF1 <-> V(~w,~w)) &&\n",
		    [F,Node(P),F,Node(P),T]) || {F,P} <- flags()],
     bits_text("PC", ab, 16, 0, Names),
     bits_text("ADDR1", ab, 16, 3, Names),
     bits_text("ADDR2", ab, 16, Fetch, Names),
     [io_lib:format("(M[~w] <-> P(~w,3)) &&\n", [K,Node(P)]) ||
	 {K,P} <- lists:enumerate(0,?DB)],
     "\n(DIFF == wrap(A0 - M, 8/unsigned)) &&\n"].

bits_text(Var, Prefix, N, T, Names) ->
    [io_lib:format("(~s[~w] <-> V(~w,~w)) &&\n",
		   [Var,K,maps:get(list_to_atom(lists:concat([Prefix,K])),Names),T])
     || K <- lists:seq(0,N-1)] ++ "\n".

%%
%% The chip as a system. Q is what a node was before time 0, R a node
%% that lost a race, W(n,k) what n would be if the others in latch k had
%% not changed
%%
system_text(Insts, Racy, Latches0, ByNode) ->
    Latches = [{K,Ns} || {K,{Ns,_}} <- lists:enumerate(Latches0)],
    Floats = maps:from_list([{N,true} || {_,Ins,_} <- Insts, {old,N} <- Ins]),
    ["system chip {\n"
     "    state V(n,time);\n"
     "    input P(n,time), Q(n,time), R(n,time), W(n,k,time);\n"
     "\n    // every group\n",
     [[item("init", call(I, Racy, "Q", "V", #{}, fun(N) -> f("V",N) end)),
       item("next", call(I, Racy, "V", "'V", #{}, fun(N) -> f("'V",N) end)),
       comment(I, ByNode)] || I <- Insts],
     "\n    // latches, groups that control each other\n",
     [[item("next", call(I, Racy, "V", "'V", maps:from_keys(Ns,true),
			 fun(N) -> io_lib:format("W(~w,~w)", [N,K]) end)) ||
	  I = {_,_,Outs} <- Insts, Outs -- Ns =/= Outs] || {K,Ns} <- Latches],
     "\n    // a latch stays when it can\n",
     [item("next",
	   ["(", lists:join(" && ", [io_lib:format("(W(~w,~w) <-> V(~w))",
						   [N,K,N]) || N <- Ns]),
	    ") -> (",
	    lists:join(" && ", [io_lib:format("('V(~w) <-> V(~w))", [N,N]) ||
				   N <- Ns]), ")"]) || {K,Ns} <- Latches],
     "\n    // a node that is cut off may get another value than it had\n",
     [item("next",
	   ["(", lists:join(" || ", [io_lib:format("(R(~w) <-> V(~w))",[N,N]) |
				     [lost(N, GM) || GM <- Gates]]), ")"]) ||
	 {N,Gates} <- lists:sort(maps:to_list(Racy)), Gates =/= always,
	 is_map_key(N, Floats)],
     "}\n"].

lost(N, {G,M}) ->
    io_lib:format("(V(~w) && !'V(~w) && ~s)",
		  [G,G,case M of
			   true -> f("R",N);
			   false -> ["!",f("R",N)];
			   _ -> io_lib:format("(R(~w) <-> 'V(~w))",[N,M])
		       end]).

item(Key, Text) -> ["    ", Key, " ", Text, ";\n"].

f(Name, N) -> [Name, "(", integer_to_list(N), ")"].

comment({_,_,Outs}, ByNode) ->
    case [atom_to_list(maps:get(N,ByNode)) || N <- Outs, is_map_key(N,ByNode)] of
	[] -> "";
	Names -> ["    // ", lists:join(" ", Names), "\n"]
    end.

%% nodes in InLoop are taken as they were
call({Name,Ins,Outs}, Racy, Old, New, InLoop, Out) ->
    Args = [case In of
		{old,N} when is_map_key(N,Racy) -> f("R", N);
		{old,N} -> f(Old, N);
		{pin,N} -> f("P", N);
		N when is_map_key(N,InLoop) -> f("V", N);
		N -> f(New, N)
	    end || In <- Ins] ++ [Out(N) || N <- Outs],
    [Name, "(", lists:join(", ",Args), ")"].

%% nodes with the same value in all states
constant([S|Ss]) ->
    [{N,V} || {N,V} <- lists:enumerate(0, binary_to_list(S)),
	      lists:all(fun(S1) -> binary:at(S1,N) =:= V end, Ss)].
