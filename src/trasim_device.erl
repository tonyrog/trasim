%%% @doc
%%%    Something on the bus beside the memory, as readTriggers and
%%%    writeTriggers in visual6502. Used with the option
%%%    device => {Module,Args} in trasim_chip:new/2.
%%%
%%%    The state is a value: going back in time (trasim_chip:back/1) takes
%%%    the device back as well.
%%% @end
-module(trasim_device).

-callback init(Args::term()) -> State::term().
%% PC is the program counter during the read. memory is to read the memory
-callback read(Addr::integer(), PC::integer(), State::term()) ->
    {byte(), State::term()} | memory.
-callback write(Addr::integer(), Data::byte(), State::term()) ->
    State::term() | memory.
%% a character from the keyboard
-callback key(Char::byte(), State::term()) -> State::term().
%% the screen: size and lines, the last is where the cursor is
-callback screen(State::term()) -> {Columns::integer(), Rows::integer(),
				    [string()]}.
%% true when it is only waiting for a key
-callback idle(State::term()) -> boolean().
