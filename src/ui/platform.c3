module c3ed::platform;
import std, c3ed::config;
import std::gfx::x11 @public, std::gfx::wl @public, std::gfx::macos @public;

alias Key = GfxKey;
alias is_key_pressed = gfx::is_key_pressed;
alias is_key_down = gfx::is_key_down;
alias is_mouse_pressed = gfx::is_mouse_pressed;
alias is_mouse_down = gfx::is_mouse_down;

const int WINDOW_MARGIN_Y @private = 28;
const int MAX_CLIPBOARD_SIZE @private = 15 * 1024 * 1024;

GfxWindow* window @private;
Clock start_time @private;
Clock frame_start @private;
NanoDuration frame_time @private;

GfxMouseIcon mouse_icon @private;
bool[gfx::GFX_KEYS] repeated_keys @private;
List{Char32} typed_chars @private;
float wheel @private;
String pasted_text @private;

<* Opens a maximized window, sized to the monitor or `width` by `height` if there is none. *>
fn void? init_window(int width, int height, String title)
{
	gfx::init(title, { .init_opengl })!;
	defer catch gfx::finalize();

	GfxGlHints* hints = gfx::get_global_opengl_hints();
	hints.major = 3;
	hints.minor = 3;
	hints.depth = 0;

	GfxSize size = { width, height };
	if (try monitor = gfx::get_primary_monitor()) size = monitor.mode.size - { 0, WINDOW_MARGIN_Y };
	window = gfx::create_window(title, 0, 0, ...size, { .open_gl, .maximize, .focus })!;
	gfx::set_current_opengl_window(window);
	init_canvas()!;

	typed_chars.init(mem);
	gfx::set_event_callback(KEY_PRESSED, &on_key_pressed);
	gfx::set_event_callback(KEY_CHAR, &on_key_char);
	gfx::set_event_callback(MOUSE_SCROLL, &on_mouse_scroll);
	gfx::set_event_callback(CLIPBOARD_RECEIVED, &on_clipboard_received);
	start_time = frame_start = clock::now();
}

<* True once per close request. *>
fn bool should_close()
{
	bool is_requested = window.should_close();
	window.set_should_close(false);
	return is_requested;
}

fn float get_frame_time() => (float)frame_time.to_sec();
fn double get_time() => start_time.to_now().to_sec();
fn GfxSize get_screen_size() => window.get_size();

fn void end_frame()
{
	flush();
	window.swap_opengl_buffers();
}

<*
 Sleeps until input arrives or `seconds` pass, then handles all pending input.

 @return "True if the mouse moved and nothing else happened"
*>
fn bool wait_events(double seconds)
{
	repeated_keys = {};
	typed_chars.clear();
	wheel = 0;
	pasted_text = "";

	GfxEvent? event = gfx::wait(max(time::from_float(seconds), time::MS));
	int moves, events;
	while (try received = event)
	{
		if (received.type == MOUSE_MOTION) moves++;
		events++;
		event = gfx::peep();
	}
	frame_time = frame_start.mark();
	bool is_queue_full = events == gfx::MAX_EVENTS;
	return events > 0 && moves == events && !is_queue_full;
}

fn void on_key_pressed(GfxEvent* event) @private
{
	if (event.key.repeat) repeated_keys[event.key.value] = true;
	$if $feat(MACOS):
		// std::gfx sends no KEY_CHAR on macOS.
		if (event.key.mod.super || (event.key.mod.control && !event.key.mod.alt)) return;
		ObjId chars = macos::ctx.app.send(ObjId, "currentEvent").send(ObjId, "characters");
		StringIterator iterator = chars.send(ZString, "UTF8String").str_view().iterator();
		while (try codepoint = iterator.next())
		{
			bool is_function_key = codepoint & 0xFF00 == 0xF700;
			if (!is_function_key) push_char(codepoint);
		}
	$endif
}

fn void on_key_char(GfxEvent* event) @private
{
	if (!is_shortcut_char()) push_char(event.key_char.value);
}

fn void push_char(Char32 codepoint) @private
{
	bool is_control = codepoint < 32 || (codepoint > 126 && codepoint < 160);
	if (!is_control) typed_chars.push(codepoint);
}

<* True while Ctrl or Alt is held, but not AltGr. *>
fn bool is_shortcut_char() @private
{
	$if $feat(WIN32):
		// Windows reports AltGr as Ctrl and Alt.
		return is_ctrl_down() != is_alt_down();
	$else
		return is_ctrl_down() || is_key_down(ALT_L) || (is_key_down(ALT_R) && !is_right_alt_altgr());
	$endif
}

fn bool is_right_alt_altgr() @private @feat(!WIN32)
{
	const uint ISO_LEVEL3_SHIFT = 0xFE03;
	uint keycode = GfxKey.ALT_R.to_api();
	$if $feat(WAYLAND_ENABLED):
		if (wl::ctx.xkb_state)
		{
			uint* symbols;
			return wl::xkb_state_key_get_syms(wl::ctx.xkb_state, keycode, &symbols) == 1 && symbols[0] == ISO_LEVEL3_SHIFT;
		}
	$endif
	$if $feat(X11_ENABLED):
		XkbStateRec state;
		x11::xkbGetState(x11::ctx.display, x11::XKB_USE_CORE_KBD, &state);
		return x11::xkbKeycodeToKeysym(x11::ctx.display, (KeyCode)keycode, state.group, 0) == ISO_LEVEL3_SHIFT;
	$else
		return false;
	$endif
}

fn void on_mouse_scroll(GfxEvent* event) @private
{
	Vec2 delta = event.delta.vector;
	float step = math::abs(delta.x) > math::abs(delta.y) ? delta.x : delta.y;
	$if $feat(MACOS):
		const float PRECISE_SCROLL_SCALE = 0.1f;
		if (macos::ctx.app.send(ObjId, "currentEvent").send(bool, "hasPreciseScrollingDeltas")) step *= PRECISE_SCROLL_SCALE;
	$endif
	wheel += step;
}

fn GfxPoint get_mouse_pos() => window.get_mouse();

fn void set_mouse_icon(GfxMouseIcon icon)
{
	if (icon == mouse_icon) return;
	mouse_icon = icon;
	window.set_mouse_standard(icon);
}

fn float get_mouse_wheel() => wheel;
fn bool is_key_pressed_or_repeat(Key key) => is_key_pressed(key) || repeated_keys[key];
fn bool is_shift_down() => is_key_down(SHIFT_L) || is_key_down(SHIFT_R);
fn bool is_ctrl_down() => is_key_down(CONTROL_L) || is_key_down(CONTROL_R);
fn bool is_alt_down() => is_key_down(ALT_L) || is_key_down(ALT_R);
fn bool is_enter_pressed() => is_key_pressed(ENTER) || is_key_pressed(PAD_RETURN);

<* The next character typed in this frame, in the temp allocator. *>
fn String? get_typed_char() => string::from_utf32(tmem, { typed_chars.pop_first()! });

fn void on_clipboard_received(GfxEvent* event) @private
{
	pasted_text = event.clipboard.data.text;
}

<* Asks for the clipboard text, which arrives in a later frame through `get_pasted_text`. *>
fn void request_paste() => (void)gfx::request_clipboard(TEXT);

<* The text that arrived in this frame, valid until the next one. *>
fn String? get_pasted_text() => pasted_text ?: NOT_FOUND~;

fn void set_clipboard(String text)
{
	if (text.len > MAX_CLIPBOARD_SIZE) return;
	gfx::write_clipboard(&&{ text, TEXT });
}
