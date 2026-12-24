%%% @doc
%%%    A running chip: transistors, memory and clock, after macros.js and
%%%    chip-*/support.js in visual6502.
%%%
%%%    C0 = trasim_chip:new(trasim:load_cpu("6502")),
%%%    C1 = trasim_chip:step(C0),            half a clock cycle
%%%    C2 = trasim_chip:step_instruction(C1),
%%%    C3 = trasim_chip:back(C2),            half a clock cycle back
%%%    trasim_chip:status(C3).
%%%
%%%    The transistor state is mutable, only use the last value returned.
%%% @end
-module(trasim_chip).

-export([new/1, new/2, reset/1]).
-export([step/1, step/2, step_instruction/1, back/1]).
-export([status/1, regs/1, reg/2, bits/2, bit/2, states/1, cycle/1]).
-export([peek/2, sim/1, net/1, node_id/2]).
-export([bus/1, flags/1, stack/2]).
-export([key/2, screen/1, idle/1]).

-define(HISTORY, 5000).  %% half cycles to go back

-record(chip,
	{
	 type    :: string(),
	 names   :: #{ atom() => integer() },
	 net     :: trasim_sim:net(),
	 sim     :: trasim_sim:sim(),
	 program :: #{ integer() => byte() },
	 mem     :: #{ integer() => byte() },
	 abus    :: [integer()],               %% address nodes
	 dbus    :: [integer()],               %% data nodes
	 device  :: none | {module(),term()},  %% {Module,Args}
	 dstate  :: term(),
	 access  = none :: none | {r,integer(),byte()} | {w,integer()},
	 cycle = 0 :: integer(),      %% half cycles since reset
	 history = #{} :: #{ integer() => term() }
	}).

new(Cpu) -> new(Cpu, #{}).

%% Opts:
%%   load => [{Address, File | binary()}]  files are also looked for in priv
%%   program => [byte()] | binary()    default is the visual6502 test program
%%                                     when there is no load
%%   address => integer()              where program is loaded (0)
%%   start => integer()                reset vector (6502, 6800), default is
%%                                     the vector in what is loaded or its
%%                                     first address
%%   device => {Module,Args}           see trasim_device
new(Cpu, Opts) ->
    Type = trasim:cpu_name(Cpu),
    Names = trasim:cpu_names(Cpu),
    Net = net(Cpu),
    Load = [{A, contents(F)} || {A,F} <- maps:get(load, Opts, [])],
    Program = case Opts of
		  #{program := P} ->
		      [{maps:get(address, Opts, 0), iolist_to_binary(P)}];
		  _ when Load =:= [] ->
		      [{maps:get(address, Opts, 0),
			list_to_binary(program(Type))}];
		  _ -> []
	      end,
    Parts = [{First,_}|_] = Program ++ Load,
    Mem = lists:foldl(fun({A,Bin}, M) -> put_mem(A, Bin, M) end, #{}, Parts),
    Bus = fun(Bus) -> [maps:get(Pin, Names) || Pin <- pins(Bus)] end,
    reset(#chip { type = Type, names = Names, net = Net,
		  sim = trasim_sim:new(Net),
		  abus = Bus(ab), dbus = Bus(db),
		  device = maps:get(device, Opts, none),
		  program = vector(Type, maps:get(start, Opts, First),
				   is_map_key(start, Opts), Mem),
		  mem = #{} }).

contents(Bin) when is_binary(Bin) -> Bin;
contents(File) ->
    case file:read_file(File) of
	{ok,Bin} -> Bin;
	{error,enoent} ->
	    case file:read_file(filename:join(code:priv_dir(trasim), File)) of
		{ok,Bin} -> Bin;
		{error,Reason} -> error({Reason,File})
	    end;
	{error,Reason} -> error({Reason,File})
    end.

put_mem(A, Bin, Mem) when A >= 0, A+byte_size(Bin) =< 16#10000 ->
    maps:merge(Mem, maps:from_list(lists:enumerate(A, binary_to_list(Bin))));
put_mem(A, Bin, _Mem) ->
    error({outside_memory, A, byte_size(Bin)}).

vector("z80", _Start, _Given, Mem) -> Mem;
vector(Type, Start, Given, Mem) ->
    {Lo,Hi} = case Type of
		  "6502" -> {16#fffc,16#fffd};
		  "6800" -> {16#ffff,16#fffe}
	      end,
    if not Given, is_map_key(Lo, Mem), is_map_key(Hi, Mem) -> Mem;
       true -> Mem#{ Lo => Start band 255, Hi => Start bsr 8 }
    end.

net(Cpu) ->
    trasim_sim:net((trasim:cpu_net(Cpu))#{
		     float => case trasim:cpu_name(Cpu) of
				  "z80" -> largest;
				  _ -> any
			      end}).

reset(C) ->
    trasim_sim:reset(C#chip.sim),
    DState = case C#chip.device of
		 none -> none;
		 {Mod,Args} -> Mod:init(Args)
	     end,
    C1 = power_on(C#chip.type, C#chip { mem = C#chip.program,
					dstate = DState, access = none }),
    C1#chip { cycle = 0, history = #{} }.

power_on("6502", C) ->
    low(C, res), low(C, clk0),
    high(C, rdy), low(C, so), high(C, irq), high(C, nmi),
    trasim_sim:recalc_all(C#chip.sim),
    [begin high(C, clk0), low(C, clk0) end || _ <- lists:seq(1,8)],
    high(C, res),
    half_steps(18, C);
power_on("6800", C) ->
    low(C, reset), high(C, phi1), low(C, phi2), low(C, dbe),
    high(C, dbe), low(C, tsc), high(C, halt), high(C, irq), high(C, nmi),
    trasim_sim:recalc_all(C#chip.sim),
    [begin
	 low(C, phi1), high(C, phi2), high(C, dbe),
	 low(C, phi2), low(C, dbe), high(C, phi1)
     end || _ <- lists:seq(1,8)],
    high(C, reset),
    half_steps(6, C);
power_on("z80", C) ->
    low(C, '_reset'), high(C, clk), high(C, '_busrq'), high(C, '_int'),
    high(C, '_nmi'), high(C, '_wait'),
    trasim_sim:recalc_all(C#chip.sim),
    C1 = half_steps(31, C),
    high(C1, '_reset'),
    C1.

half_steps(0, C) -> C;
half_steps(N, C) -> half_steps(N-1, half_step(C#chip.type, C)).

half_step("6502", C) ->
    case bit(C, clk0) of
	1 -> low(C, clk0), read_bus(C, bit(C,rw) =:= 1);
	0 -> high(C, clk0), write_bus(C, bit(C,rw) =:= 0)
    end;
half_step("6800", C) ->
    case bit(C, phi2) of
	1 ->
	    low(C, phi2), low(C, dbe), high(C, phi1),
	    read_bus(C, bit(C,rw) =:= 1);
	0 ->
	    high(C, phi1), low(C, phi1), high(C, phi2), high(C, dbe),
	    write_bus(C, bit(C,rw) =:= 0)
    end;
half_step("z80", C) ->
    case bit(C, clk) of
	1 -> low(C, clk);
	0 -> high(C, clk)
    end,
    [Rd,Mreq,M1,Iorq] = [bit(C,X) || X <- ['_rd','_mreq','_m1','_iorq']],
    %% a read and a write go on for more than one half cycle
    C1 = if Rd =:= 0, Mreq =:= 0 ->
		 A = address(C),
		 case C#chip.access of
		     {r,A,D} -> put_bus(C, D);
		     _ -> read_bus(C, true)
		 end;
	    M1 =:= 0, Iorq =:= 0 -> put_bus(C, 16#e9);
	    true -> put_bus(C, 16#ff)
	 end,
    case {bit(C1,'_wr'), C1#chip.access} of
	{0,{w,_}} -> C1;
	{0,_} -> write_bus(C1, true);
	{1,_} when Rd =:= 0, Mreq =:= 0 -> C1;
	{1,_} -> C1#chip { access = none }
    end.

read_bus(C, true) ->
    A = address(C),
    {D,C1} = read(A, C),
    put_bus(C1#chip { access = {r,A,D} }, D);
read_bus(C, false) -> C.

read(A, C = #chip{device=none}) -> {peek(C, A), C};
read(A, C = #chip{device={Mod,_},dstate=DState}) ->
    case Mod:read(A, pc(C), DState) of
	memory -> {peek(C, A), C};
	{D,DState1} -> {D, C#chip { dstate = DState1 }}
    end.

put_bus(C, D) ->
    trasim_sim:set(C#chip.sim, drive(C#chip.dbus, D)),
    C.

drive([N|Ns], D) -> [{N, D band 1}|drive(Ns, D bsr 1)];
drive([], _) -> [].

write_bus(C, true) ->
    A = address(C),
    D = trasim_sim:bits(C#chip.sim, C#chip.dbus),
    write(A, D, C#chip { access = {w,A} });
write_bus(C, false) -> C.

write(A, D, C = #chip{device={Mod,_},dstate=DState}) ->
    case Mod:write(A, D, DState) of
	memory -> C#chip { mem = (C#chip.mem)#{ A => D }};
	DState1 -> C#chip { dstate = DState1 }
    end;
write(A, D, C) -> C#chip { mem = (C#chip.mem)#{ A => D }}.

address(C) -> trasim_sim:bits(C#chip.sim, C#chip.abus).

%% half a clock cycle
step(C = #chip{cycle=N, history=H, sim=Sim}) ->
    H1 = maps:remove(N-?HISTORY,
		     H#{ N => {trasim_sim:save(Sim), C#chip.mem,
			       C#chip.dstate, C#chip.access} }),
    C1 = half_step(C#chip.type, C),
    C1#chip { cycle = N+1, history = H1 }.

step(C, 0) -> C;
step(C, N) when N > 0 -> step(step(C), N-1).

%% to the next instruction fetch
step_instruction(C) -> until_fetch(step(C), 200).

until_fetch(C, 0) -> C;  %% halted
until_fetch(C, N) ->
    case fetch(C#chip.type, C) of
	true -> C;
	false -> until_fetch(step(C), N-1)
    end.

fetch("6502", C) -> bit(C,sync) =:= 1 andalso bit(C,clk0) =:= 0;
fetch("6800", C) -> bit(C,sync) =:= 1 andalso bit(C,phi2) =:= 1;
fetch("z80", C) ->  %% when m1 goes low
    bit(C,'_m1') =:= 0 andalso
	begin
	    {{Before,_},_,_,_} = maps:get(C#chip.cycle-1, C#chip.history),
	    binary:at(Before, node_id(C,'_m1')) =:= 1
	end.

%% half a clock cycle back
back(C = #chip{cycle=N, history=H}) ->
    case maps:take(N-1, H) of
	{{State,Mem,DState,Access},H1} ->
	    trasim_sim:restore(C#chip.sim, State),
	    C#chip { cycle = N-1, mem = Mem, history = H1,
		     dstate = DState, access = Access };
	error -> C
    end.

%%
%% The device
%%

%% a character from the keyboard
key(_Char, C = #chip{device=none}) -> C;
key(Char, C = #chip{device={Mod,_},dstate=DState}) ->
    C#chip { dstate = Mod:key(Char, DState) }.

%% {Columns,Rows,Lines} | none
screen(#chip{device=none}) -> none;
screen(#chip{device={Mod,_},dstate=DState}) -> Mod:screen(DState).

%% waiting for a key?
idle(#chip{device=none}) -> false;
idle(#chip{device={Mod,_},dstate=DState}) -> Mod:idle(DState).

%%
%% Look at the chip
%%

cycle(#chip{cycle=N}) -> N.
sim(#chip{sim=Sim}) -> Sim.
states(#chip{sim=Sim}) -> trasim_sim:states(Sim).
peek(#chip{mem=Mem}, A) -> maps:get(A, Mem, 0).

node_id(#chip{names=Names}, Name) -> maps:get(Name, Names).

high(C, Name) -> trasim_sim:high(C#chip.sim, node_id(C, Name)).
low(C, Name) -> trasim_sim:low(C#chip.sim, node_id(C, Name)).

bit(C, Name) -> trasim_sim:get(C#chip.sim, node_id(C, Name)).

%% bits(C, ab), bits(C, [p0,p1])
bits(C, Name) when is_atom(Name) -> bits(C, pins(Name));
bits(C, Pins) ->
    trasim_sim:bits(C#chip.sim, [node_id(C, Pin) || Pin <- Pins]).

pins(ab) -> pins(ab, 16);
pins(Name) -> pins(Name, 8).

pins(Name, N) ->
    [list_to_atom(atom_to_list(Name)++integer_to_list(I)) ||
	I <- lists:seq(0,N-1)].

reg(C, Name) ->
    {_,V,_} = lists:keyfind(Name, 1, regs(C)),
    V.

pc(C = #chip{type="z80"}) -> word(C, reg_pch, reg_pcl);
pc(C) -> word(C, pch, pcl).

%% [{Name,Value,Bits}]
regs(C) -> regs(C#chip.type, C).

regs("6502", C) ->
    [{pc, word(C,pch,pcl), 16}] ++
	[{R, bits(C,R), 8} || R <- [a,x,y,s]] ++
	[{p, flags(C, [p7,p6,1,p4,p3,p2,p1,p0]), 8}];
regs("6800", C) ->
    [{pc, word(C,pch,pcl), 16}, {a, bits(C,acca), 8}, {b, bits(C,accb), 8},
     {ix, word(C,ixh,ixl), 16}, {sp, word(C,sph,spl), 16},
     {p, flags(C, [1,1,flagh,flagi,flagn,flagz,flagv,flagc]), 8}];
regs("z80", C) ->
    %% the exchange instructions only swap names
    {A,F} = case bit(C, ex_af) of
		0 -> {reg_aa, reg_ff};
		1 -> {reg_a, reg_f}
	    end,
    {B1,C1,DE,HL,Ex} =
	case bit(C, ex_bcdehl) of
	    1 -> {reg_bb,reg_cc,{reg_dd,reg_ee},{reg_hh,reg_ll},ex_dehl1};
	    0 -> {reg_b,reg_c,{reg_d,reg_e},{reg_h,reg_l},ex_dehl0}
	end,
    {{D,E},{H,L}} = case bit(C, Ex) of
			1 -> {HL,DE};
			0 -> {DE,HL}
		    end,
    [{pc, word(C,reg_pch,reg_pcl), 16}, {a, bits(C,A), 8}, {f, bits(C,F), 8},
     {bc, word(C,B1,C1), 16}, {de, word(C,D,E), 16}, {hl, word(C,H,L), 16},
     {ix, word(C,reg_ixh,reg_ixl), 16}, {iy, word(C,reg_iyh,reg_iyl), 16},
     {sp, word(C,reg_sph,reg_spl), 16}].

word(C, Hi, Lo) -> bits(C,Hi)*256 + bits(C,Lo).

flags(C, Flags) ->
    lists:foldl(fun(1, V) -> 2*V + 1;
		   (Flag, V) -> 2*V + bit(C,Flag)
		end, 0, Flags).

%% [{Letter,0|1}], - for not used
flags(C = #chip{type=Type}) ->
    {_,V,_} = lists:keyfind(case Type of "z80" -> f; _ -> p end, 1, regs(C)),
    Names = case Type of
		"6502" -> "NV-BDIZC";
		"6800" -> "--HINZVC";
		"z80" -> "SZ-H-PNC"
	    end,
    [{F, (V bsr I) band 1} || {F,I} <- lists:zip(Names, lists:seq(7,0,-1))].

%% [{Address,Byte}] the last N bytes pushed, last first
stack(C = #chip{type="6502"}, N) ->
    S = bits(C, s),
    [{A, peek(C,A)} || A <- lists:seq(16#101+S, min(16#1ff, 16#100+S+N))];
stack(C = #chip{type=Type}, N) ->
    {_,SP,_} = lists:keyfind(sp, 1, regs(C)),
    %% the 6800 points at the next free byte
    First = case Type of "6800" -> SP+1; "z80" -> SP end,
    [{A, peek(C,A)} || A <- lists:seq(First, min(16#ffff, First+N-1))].

%% {Clock,r|w|-,Address,Data}
bus(C) ->
    {Clk,Rw} = case C#chip.type of
		   "6502" -> {clk0, rw(bit(C,rw))};
		   "6800" -> {phi2, rw(bit(C,rw))};
		   "z80" ->
		       {clk, case {bit(C,'_rd'),bit(C,'_wr')} of
				 {0,_} -> $r; {_,0} -> $w; _ -> $-
			     end}
	       end,
    {bit(C,Clk), Rw, address(C), trasim_sim:bits(C#chip.sim, C#chip.dbus)}.

%% One line, cycle bus and registers
status(C) ->
    {Clk,Rw,A,D} = bus(C),
    lists:flatten(
      [io_lib:format("~s ~w/~w ~s ~c ~s ", [C#chip.type, C#chip.cycle div 2,
					    Clk, hex(A,16), Rw, hex(D,8)]),
       [[" ",string:uppercase(atom_to_list(R)),"=",hex(V,N)] ||
	   {R,V,N} <- regs(C)]]).

rw(1) -> $r;
rw(0) -> $w.

hex(V, Bits) ->
    string:right(string:lowercase(integer_to_list(V,16)), Bits div 4, $0).

%% testprogram.js
program("6502") ->
    [16#a9,16#00,            %% LDA #$00
     16#20,16#10,16#00,      %% JSR $0010
     16#4c,16#02,16#00,      %% JMP $0002
     16#00,16#00,16#00,16#00,16#00,16#00,16#00,16#40,
     16#e8,                  %% INX
     16#88,                  %% DEY
     16#e6,16#0f,            %% INC $0F
     16#38,                  %% SEC
     16#69,16#02,            %% ADC #$02
     16#60];                 %% RTS
program("6800") ->
    [16#ce,16#43,16#21,      %% LDX #4321
     16#35,                  %% TXS
     16#ce,16#80,16#00,      %% LDX #8000
     16#c6,16#40,            %% LDAB #$40
     16#bd,16#00,16#10,      %% JSR $0010
     16#7e,16#00,16#09,      %% JMP $0009
     16#01,                  %% NOP
     16#4a,                  %% DECA
     16#e7,16#00,            %% STAB 0,X
     16#7c,16#00,16#0f,      %% INC $0F
     16#0d,                  %% SEC
     16#c9,16#02,            %% ADCB #$02
     16#39];                 %% RTS
program("z80") ->
    [16#00,16#31,16#00,16#01,16#cd,16#0b,16#00,16#00,16#21,16#78,16#56,
     16#21,16#34,16#12,16#e5,16#00,16#00,16#3c,16#04,16#15,16#24,16#eb,
     16#00,16#3c,16#04,16#15,16#24,16#d9,16#00,16#3c,16#04,16#15,16#24,
     16#eb,16#00,16#3c,16#04,16#15,16#24,16#08,16#00,16#3c,16#04,16#15,
     16#24,16#00,16#00,16#00,16#21,16#00,16#01,16#36,16#cc,16#00,16#7e,
     16#00,16#21,16#34,16#12,16#31,16#fe,16#dc,16#e5,16#21,16#78,16#56,
     16#e3,16#dd,16#21,16#bc,16#9a,16#dd,16#e3,16#76,16#00].
