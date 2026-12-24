%%% @doc
%%%    Draw the cpu with OpenGL (glp) in the epxw window of trasim, as in
%%%    glp_epxw: drawn offscreen in a hidden context, read back and put in
%%%    the pixmap. All segments are sent to the GPU once, zoom, scroll and
%%%    layers on/off are uniforms.
%%%
%%%    trasim:show("6502", glp)
%%%
%%%    glp is only needed in runtime.
%%% @end
-module(trasim_glp).

-export([open/1, close/1, draw/4]).
-export([snap/2]).

%% from glp/include/gl.hrl, here to compile without glp
-define(GL_LINES,            16#0001).
-define(GL_TRIANGLES,        16#0004).
-define(GL_LEQUAL,           16#0203).
-define(GL_DEPTH_TEST,       16#0B71).
-define(GL_UNPACK_ALIGNMENT, 16#0CF5).
-define(GL_TEXTURE_2D,       16#0DE1).
-define(GL_UNSIGNED_BYTE,    16#1401).
-define(GL_FLOAT,            16#1406).
-define(GL_LUMINANCE,        16#1909).
-define(GL_NEAREST,          16#2600).
-define(GL_TEXTURE_MAG_FILTER, 16#2800).
-define(GL_TEXTURE_MIN_FILTER, 16#2801).
-define(GL_DEPTH_BUFFER_BIT, 16#00000100).
-define(GL_COLOR_BUFFER_BIT, 16#00004000).
-define(GL_ARRAY_BUFFER,     16#8892).
-define(GL_STATIC_DRAW,      16#88E4).
-define(GL_FRAGMENT_SHADER,  16#8B30).
-define(GL_VERTEX_SHADER,    16#8B31).
-define(GL_COMPILE_STATUS,   16#8B81).
-define(GL_LINK_STATUS,      16#8B82).

-define(W, 800).
-define(H, 800).
-define(NLAYERS, 6).
%% texture with the state of the nodes
-define(TEX_W, 64).
-define(TEX_H, 64).

%% Used by the process that calls open/1
open(Cpu) ->
    epx:start(),
    {ok, Ctx} = glp:create_context(#{visible => false, width => 16,
				     height => 16}),
    glp:make_current(Ctx),
    (init_gl(Cpu))#{ctx => Ctx, fbo => undefined}.

close(#{ctx := Ctx}) ->
    glp:release_current(),
    glp:close(Ctx).

%% Draw the window rectangle, View is what of the cpu to show in it:
%% scale, xpos, ypos, selected, outline, states
draw(Pixels, {X,Y,W,H}, View, GL = #{fbo := Fbo0}) when W > 0, H > 0 ->
    Fbo = glp_fbo:ensure(Fbo0, W, H),
    glp_fbo:bind(Fbo),
    draw(maps:merge(GL, View#{w => W, h => H})),
    Rgba = glp_fbo:read(Fbo, W, H),
    %% window pixels, so without the view transform
    Ltm = epx:pixmap_ltm_get(Pixels),
    epx:pixmap_ltm_reset(Pixels),
    epx:pixmap_put_pixels(Pixels, X, Y, W, H, rgba, Rgba),
    epx:pixmap_ltm_set(Pixels, Ltm),
    GL#{fbo => Fbo};
draw(_Pixels, _Rect, _View, GL) ->
    GL.

%% Draw W x H pixels offscreen, returns rgba, top row first
%% Opts: width,height,scale,xpos,ypos (as the view in epxw),selected,outline,
%% states
snap(Cpu, Opts) ->
    {ok, Ctx} = glp:create_context(#{visible => false, width => 16,
				     height => 16}),
    glp:make_current(Ctx),
    try
	S0 = #{w := W, h := H} =
	    maps:merge((init_gl(Cpu))#{w => ?W, h => ?H},
		       maps:fold(fun(width, V, M) -> M#{w => V};
				    (height, V, M) -> M#{h => V};
				    (K, V, M) -> M#{K => V}
				 end, #{}, Opts)),
	S = case Opts of #{scale := _} -> S0; _ -> fit(S0) end,
	Fbo = glp_fbo:new(W, H),
	glp_fbo:bind(Fbo),
	draw(S),
	Pixels = glp_fbo:read(Fbo, W, H),
	glp_fbo:free(Fbo),
	Pixels
    after
	glp:release_current(),
	glp:close(Ctx)
    end.

%%
%% GL objects
%%

init_gl(Cpu) ->
    {_Xmin,_Ymin,Xmax,Ymax} = trasim:cpu_box(Cpu),
    Segs = trasim:cpu_segments(Cpu),
    N = length(Segs),
    true = lists:max([Id || {Id,_,_} <- Segs]) < ?TEX_W*?TEX_H,
    {Tris, Lines} = vertices(Segs, N, 1, [], []),
    Prog = program(),
    [TriBuf, LineBuf] = glp:genBuffers(2),
    upload(TriBuf, Tris),
    upload(LineBuf, Lines),
    [Tex] = glp:genTextures(1),
    glp:exec([{bindTexture, ?GL_TEXTURE_2D, Tex},
	      {texParameteri, ?GL_TEXTURE_2D, ?GL_TEXTURE_MIN_FILTER,
	       ?GL_NEAREST},
	      {texParameteri, ?GL_TEXTURE_2D, ?GL_TEXTURE_MAG_FILTER,
	       ?GL_NEAREST},
	      {pixelStorei, ?GL_UNPACK_ALIGNMENT, 1}]),
    #{ box => {Xmax, Ymax},
       prog => Prog, tex => Tex, states => <<>>,
       u_states => glp:getUniformLocation(Prog, "states"),
       u_view => glp:getUniformLocation(Prog, "view"),
       u_size => glp:getUniformLocation(Prog, "size"),
       u_layers => glp:getUniformLocation(Prog, "layers"),
       a_vertex => glp:getAttribLocation(Prog, "vertex"),
       tris => {TriBuf, byte_size(Tris) div 16},
       lines => {LineBuf, byte_size(Lines) div 16},
       scale => 1.0, xpos => 0.0, ypos => 0.0,
       selected => 2#1, outline => false }.

upload(Buf, Bin) ->
    glp:bindBuffer(?GL_ARRAY_BUFFER, Buf),
    glp:bufferData(?GL_ARRAY_BUFFER, glp:data(Bin), ?GL_STATIC_DRAW),
    glp:bindBuffer(?GL_ARRAY_BUFFER, 0).

%% vertex is x, y, depth, 8*node + layer. A later segment is nearer so it covers
%% the earlier ones, whatever order fills and lines are drawn in.
vertices([{Id,Layer,Ds}|Segs], N, I, Tris, Lines) ->
    Z = 1.0 - 2.0*I/(N+1),
    V = fun(X, Y) ->
		<<X:32/float-native, Y:32/float-native,
		  Z:32/float-native, (8*Id+Layer):32/float-native>>
	end,
    Ts = [begin
	      A = V(Xl0,Y0), B = V(Xr0,Y0), C = V(Xl1,Y1), D = V(Xr1,Y1),
	      [A,B,C, C,B,D]
	  end || {Y0,Xl0,Xr0,Y1,Xl1,Xr1} <- trasim_tess:trapezoids(Ds)],
    Ls = [[V(X0,Y0),V(X1,Y1)] || {X0,Y0,X1,Y1} <- trasim_tess:edges(Ds)],
    vertices(Segs, N, I+1, [Ts|Tris], [Ls|Lines]);
vertices([], _N, _I, Tris, Lines) ->
    {iolist_to_binary(Tris), iolist_to_binary(Lines)}.

%% GLSL 1.20 to run with the legacy profile on macOS as well.
%% view = scale, xpos, ypos, layers = r,g,b,visible
vertex_shader() -> "
#version 120
attribute vec4 vertex;
uniform vec3 view;
uniform vec2 size;
uniform vec4 layers[12];     // low, high
uniform sampler2D states;    // 64 x 64 nodes
varying vec3 color;
void main() {
    float node = floor(vertex.w / 8.0);
    vec2 at = (vec2(mod(node, 64.0), floor(node / 64.0)) + 0.5) / 64.0;
    int high = texture2DLod(states, at, 0.0).r > 0.0 ? 6 : 0;
    vec4 layer = layers[int(mod(vertex.w, 8.0) + 0.5) + high];
    // an integer coordinate is the center of a pixel, as in epx
    vec2 p = (vertex.xy - view.yz) * view.x + 0.5;
    color = layer.rgb;
    if (layer.a > 0.5)
        gl_Position = vec4(2.0*p.x/size.x - 1.0, 1.0 - 2.0*p.y/size.y,
                           vertex.z, 1.0);
    else
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);  // outside, not drawn
}
".

fragment_shader() -> "
#version 120
varying vec3 color;
void main() { gl_FragColor = vec4(color, 1.0); }
".

program() ->
    P = glp:createProgram(),
    [begin
	 Sh = glp:createShader(Type),
	 glp:shaderSource(Sh, [Src]),
	 glp:compileShader(Sh),
	 case glp:getShaderiv(Sh, ?GL_COMPILE_STATUS) of
	     1 -> ok;
	     _ -> error({shader, glp:getShaderInfoLog(Sh, 8192)})
	 end,
	 glp:attachShader(P, Sh),
	 glp:deleteShader(Sh)
     end || {Type,Src} <- [{?GL_VERTEX_SHADER, vertex_shader()},
			   {?GL_FRAGMENT_SHADER, fragment_shader()}]],
    glp:linkProgram(P),
    case glp:getProgramiv(P, ?GL_LINK_STATUS) of
	1 -> P;
	_ -> error({link, glp:getProgramInfoLog(P, 8192)})
    end.

%%
%% Draw
%%

draw(S = #{w := W, h := H, prog := Prog, scale := Scale, xpos := X, ypos := Y,
	   u_view := UView, u_size := USize, u_layers := ULayers,
	   u_states := UStates, tex := Tex, states := States,
	   selected := Sel, outline := Outline}) ->
    Pad = 8*(?TEX_W*?TEX_H - byte_size(States)),
    glp:exec([{viewport, 0, 0, W, H},
	      {clearColor, 178/255, 178/255, 178/255, 1.0},  %% grey2 in epx
	      {clear, ?GL_COLOR_BUFFER_BIT bor ?GL_DEPTH_BUFFER_BIT},
	      {enable, ?GL_DEPTH_TEST},
	      {depthFunc, ?GL_LEQUAL},
	      {useProgram, Prog},
	      {uniform3f, UView, Scale, X, Y},
	      {uniform2f, USize, W, H},
	      {bindTexture, ?GL_TEXTURE_2D, Tex},
	      {texImage2D, ?GL_TEXTURE_2D, 0, ?GL_LUMINANCE, ?TEX_W, ?TEX_H, 0,
	       ?GL_LUMINANCE, ?GL_UNSIGNED_BYTE, <<States/binary,0:Pad>>},
	      {uniform1i, UStates, 0},
	      {uniform4fv, ULayers, layers(Sel)}]),
    %% the lines are drawn with the fill as well, epx fills cover their edges
    if Outline -> ok;
       true -> draw_buffer(?GL_TRIANGLES, maps:get(tris, S), S)
    end,
    draw_buffer(?GL_LINES, maps:get(lines, S), S),
    glp:useProgram(0).

layers(Sel) ->
    << <<(R/255):32/float-native, (G/255):32/float-native,
	 (B/255):32/float-native, ((Sel bsr L) band 1):32/float-native>> ||
	Color <- [fun rgb/1, fun trasim_run:high_color/1],
	L <- lists:seq(0, ?NLAYERS-1),
	{R,G,B} <- [Color(trasim:layer_color(L))] >>.

%% opaque, as the solid fill in epx
rgb({_A,R,G,B}) -> {R,G,B};
rgb(RGB) -> RGB.

draw_buffer(Mode, {Buf, Count}, #{a_vertex := A}) ->
    glp:exec([{bindBuffer, ?GL_ARRAY_BUFFER, Buf},
	      {enableVertexAttribArray, A},
	      {vertexAttribPointer, A, 4, ?GL_FLOAT, 0, 0, 0},
	      {drawArrays, Mode, 0, Count},
	      {disableVertexAttribArray, A},
	      {bindBuffer, ?GL_ARRAY_BUFFER, 0}]).

fit(S = #{w := W, h := H, box := {Xmax,Ymax}}) ->
    S#{scale => min(W/Xmax, H/Ymax), xpos => 0.0, ypos => 0.0}.
