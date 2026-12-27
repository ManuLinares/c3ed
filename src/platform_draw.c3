module c3ed::platform;
import std, opengl, c3ed::config;

excuse SHADER_FAILED;

const int ATLAS_SIZE = 2048;
<* The texel at the atlas origin is opaque, for shapes. *>
const Vec2 WHITE_UV @private = 0.5f / ATLAS_SIZE;

const ZString VERTEX_SHADER @private = `#version 330 core
layout(location = 0) in vec2 position;
layout(location = 1) in vec2 vertex_uv;
layout(location = 2) in vec4 vertex_color;
uniform vec2 scale;
out vec2 uv;
out vec4 color;
void main()
{
	uv = vertex_uv;
	color = vertex_color;
	gl_Position = vec4(position * scale + vec2(-1.0, 1.0), 0.0, 1.0);
}`;

const ZString FRAGMENT_SHADER @private = `#version 330 core
in vec2 uv;
in vec4 color;
uniform sampler2D atlas;
out vec4 fragment;
void main()
{
	fragment = vec4(color.rgb, color.a * texture(atlas, uv).r);
}`;

struct Vertex @private
{
	Vec2 position;
	Vec2 uv;
	Color color;
}

struct Canvas @private
{
	int scale_uniform;
	uint primitive;
	List{Vertex} vertices;
}

Canvas canvas @private;

fn void? init_canvas() @private
{
	opengl::init((GLLoadFn)&gfx::get_opengl_proc)!;
	uint program = link_program()!;
	gl::useProgram(program);
	canvas.scale_uniform = gl::getUniformLocation(program, "scale");

	uint vertex_array;
	gl::genVertexArrays(1, &vertex_array);
	gl::bindVertexArray(vertex_array);
	uint vertex_buffer;
	gl::genBuffers(1, &vertex_buffer);
	gl::bindBuffer(GL_ARRAY_BUFFER, vertex_buffer);
	gl::enableVertexAttribArray(0);
	gl::vertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, Vertex::size, (void*)$reflect(Vertex.position).offset);
	gl::enableVertexAttribArray(1);
	gl::vertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, Vertex::size, (void*)$reflect(Vertex.uv).offset);
	gl::enableVertexAttribArray(2);
	gl::vertexAttribPointer(2, 4, GL_UNSIGNED_BYTE, GL_TRUE, Vertex::size, (void*)$reflect(Vertex.color).offset);

	uint atlas;
	gl::genTextures(1, &atlas);
	gl::bindTexture(GL_TEXTURE_2D, atlas);
	gl::pixelStorei(GL_UNPACK_ALIGNMENT, 1);
	gl::texImage2D(GL_TEXTURE_2D, 0, GL_R8, ATLAS_SIZE, ATLAS_SIZE, 0, GL_RED, GL_UNSIGNED_BYTE, null);
	gl::texParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
	gl::texParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
	gl::texParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
	gl::texParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
	upload_to_atlas({ 0, 0, 1, 1 }, { 255 });

	gl::enable(GL_BLEND);
	gl::blendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
	canvas.vertices.init(mem, 4096);
}

fn void free_canvas() @private => canvas.vertices.free();

fn uint? link_program() @private
{
	uint program = gl::createProgram();
	attach_shader(program, GL_VERTEX_SHADER, VERTEX_SHADER)!;
	attach_shader(program, GL_FRAGMENT_SHADER, FRAGMENT_SHADER)!;
	gl::linkProgram(program);
	int is_linked;
	gl::getProgramiv(program, GL_LINK_STATUS, &is_linked);
	return is_linked ? program : SHADER_FAILED~;
}

fn void? attach_shader(uint program, uint kind, ZString source) @private
{
	uint shader = gl::createShader(kind);
	defer gl::deleteShader(shader);
	gl::shaderSource(shader, 1, &source, null);
	gl::compileShader(shader);
	int is_compiled;
	gl::getShaderiv(shader, GL_COMPILE_STATUS, &is_compiled);
	if (!is_compiled) return SHADER_FAILED~;
	gl::attachShader(program, shader);
}

<* The window size in pixels, which only macOS scales. *>
fn GfxSize framebuffer_size() @private => $feat(MACOS) ? window.get_size_in_pixels() : window.get_size();

fn void begin_frame()
{
	gl::viewport(0, 0, ...framebuffer_size());
	gl::uniform2f(canvas.scale_uniform, ...{ 2, -2 } / (Vec2)window.get_size());
}

fn void clear_background(Color color)
{
	gl::clearColor(...(float[<4>])color / 255.0f);
	gl::clear(GL_COLOR_BUFFER_BIT);
}

<* Draws everything queued so far. *>
fn void flush()
{
	Vertex[] vertices = canvas.vertices.array_view();
	if (!vertices) return;
	gl::bufferData(GL_ARRAY_BUFFER, vertices.len * Vertex::size, vertices.ptr, GL_STREAM_DRAW);
	gl::drawArrays(canvas.primitive, 0, vertices.len);
	canvas.vertices.clear();
}

fn void push_vertices(uint primitive, Vertex[] vertices) @private
{
	if (canvas.primitive != primitive) flush();
	canvas.primitive = primitive;
	canvas.vertices.push_all(vertices);
}

fn void push_quad(Vec2 position, Vec2 size, Vec2 uv, Vec2 uv_size, Color color) @private
{
	Vertex top_left     = { position, uv, color };
	Vertex top_right    = { position + { size.x, 0 }, uv + { uv_size.x, 0 }, color };
	Vertex bottom_left  = { position + { 0, size.y }, uv + { 0, uv_size.y }, color };
	Vertex bottom_right = { position + size, uv + uv_size, color };
	push_vertices(GL_TRIANGLES, { top_left, bottom_left, bottom_right, top_left, bottom_right, top_right });
}

fn void draw_rect(int x, int y, int width, int height, Color color)
{
	push_quad({ x, y }, { width, height }, WHITE_UV, {}, color);
}

fn void draw_rect_lines(int x, int y, int width, int height, Color color)
{
	Vec2 start = (Vec2){ x, y } + 0.5f;
	Vec2 end   = (Vec2){ x, y } + { width, height } - 0.5f;
	Vertex top_left     = { start, WHITE_UV, color };
	Vertex top_right    = { { end.x, start.y }, WHITE_UV, color };
	Vertex bottom_right = { end, WHITE_UV, color };
	Vertex bottom_left  = { { start.x, end.y }, WHITE_UV, color };
	push_vertices(GL_LINES, { top_left, top_right, top_right, bottom_right, bottom_right, bottom_left, bottom_left, top_left });
}

fn void draw_line(int start_x, int start_y, int end_x, int end_y, Color color)
{
	push_vertices(GL_LINES, { { { start_x, start_y }, WHITE_UV, color }, { { end_x, end_y }, WHITE_UV, color } });
}

fn void draw_triangle(GfxPoint first, GfxPoint second, GfxPoint third, Color color)
{
	push_vertices(GL_TRIANGLES, { { first, WHITE_UV, color }, { second, WHITE_UV, color }, { third, WHITE_UV, color } });
}

fn void begin_scissor(int x, int y, int width, int height)
{
	flush();
	GfxSize pixels = framebuffer_size();
	Vec2 scale = (Vec2)pixels / (Vec2)window.get_size();
	GfxPoint origin = (GfxPoint)({ x, y } * scale);
	GfxSize size = (GfxSize)({ width, height } * scale);
	gl::enable(GL_SCISSOR_TEST);
	gl::scissor(origin.x, pixels.y - origin.y - size.y, ...size);
}

fn void end_scissor()
{
	flush();
	gl::disable(GL_SCISSOR_TEST);
}

<* Overwrites an area of the atlas with 8-bit coverage. Call flush() first if queued glyphs use the area. *>
fn void upload_to_atlas(IntRect area, char[] coverage)
{
	gl::texSubImage2D(GL_TEXTURE_2D, 0, ...area.origin, ...area.size, GL_RED, GL_UNSIGNED_BYTE, coverage.ptr);
}

<* Draws an area of the atlas, tinted, with its top left corner at `x`, `y`. *>
fn void draw_from_atlas(IntRect area, int x, int y, Color tint)
{
	Vec2 size = area.size;
	push_quad({ x, y }, size, (Vec2)area.origin / ATLAS_SIZE, size / ATLAS_SIZE, tint);
}
