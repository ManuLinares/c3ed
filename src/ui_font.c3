module c3ed::font;
import std, stb_truetype, c3ed;

const char[] EMBEDDED_FONT_GZ = $embed("../deps/IntoneMonoNerdFontMono-Regular.ttf.gz");

const int FONT_SIZE       = 20;
const int LINE_HEIGHT     = 20;
const int VERTICAL_OFFSET = -1;

const Char32 TAB_SYMBOL @private = 0x00BB;
const Char32 TAB_ARROW @private = 0x2192;

const String[*] FALLBACK_FONTS @private = {
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/noto/NotoSansSymbols2-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansSymbols2-Regular.ttf",
	"/usr/share/fonts/noto/NotoSansSymbols-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansSymbols-Regular.ttf",
	"/usr/share/fonts/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"
};

const String[*] SCRIPT_FONT_DIRS @private = {
	"/usr/share/fonts/noto",
	"/usr/share/fonts/truetype/noto",
	"/usr/share/fonts/TTF",
	"/usr/share/fonts/opentype/noto"
};

struct ScriptFont @private
{
	Char32 first;
	Char32 last;
	String name;
}

const ScriptFont[*] SCRIPT_FONTS @private = {
	{ 0x0590, 0x05FF, "NotoSansHebrew-Regular.ttf" },
	{ 0x0600, 0x06FF, "NotoSansArabic-Regular.ttf" },
	{ 0x0900, 0x097F, "NotoSansDevanagari-Regular.ttf" },
	{ 0x0980, 0x09FF, "NotoSansBengali-Regular.ttf" },
	{ 0x0B80, 0x0BFF, "NotoSansTamil-Regular.ttf" },
	{ 0x0C00, 0x0C7F, "NotoSansTelugu-Regular.ttf" },
	{ 0x0D00, 0x0D7F, "NotoSansMalayalam-Regular.ttf" },
	{ 0x0E00, 0x0E7F, "NotoSansThai-Regular.ttf" },
	{ 0x1000, 0x109F, "NotoSansMyanmar-Regular.ttf" },
	{ 0x1200, 0x139F, "NotoSansEthiopic-Regular.ttf" },
	{ 0x1780, 0x17FF, "NotoSansKhmer-Regular.ttf" },
	{ 0x2000, 0x2BFF, "NotoSansSymbols2-Regular.ttf" },
	{ 0x1F000, 0x1FFFF, "NotoSansSymbols2-Regular.ttf" }
};

struct Face @private
{
	String path;
	char[] data;
	FontInfo info;
}

struct Glyph @private
{
	IntRect area;
	int offset_x;
	int offset_y;
}

<* The embedded font, then the fallbacks that a character needed. *>
List{Face} faces @private;
HashMap{Char32, Glyph} glyphs @private;
int pixel_size @private;
int char_width @private;
AtlasCursor atlas_cursor @private;

struct AtlasCursor @private
{
	int x;
	int y;
	int row_height;
}

fn int get_char_width() => char_width;
fn int get_char_height() => pixel_size;
fn int get_line_height() => max(1, scale_to_font(LINE_HEIGHT));

<* A length for a font of `FONT_SIZE`, in the current size. *>
fn int scale_to_font(int length) @private => (int)math::round((float)length * pixel_size / FONT_SIZE);

fn void? init()
{
	faces.init(mem);
	glyphs.init(mem, 512);
	add_face("", gzip::uncompress_bytes(mem, EMBEDDED_FONT_GZ)!);
	set_pixel_size(FONT_SIZE);
}

fn void free()
{
	foreach (&face : faces) face.free();
	faces.free();
	glyphs.free();
}

fn void Face.free(&self)
{
	self.path.free(mem);
	alloc::free(mem, self.data.ptr);
}

<* Takes over `data`. *>
fn void add_face(String path, char[] data) @private
{
	Face face = { .path = path.copy(mem), .data = data };
	if (stb_truetype::init_font(&face.info, data, 0))
	{
		faces.push(face);
		return;
	}
	face.free();
}

fn void load_face(String path) @private
{
	foreach (&face : faces)
	{
		if (face.path == path) return;
	}
	if (try data = file::load(mem, path)) add_face(path, data);
}

fn void ensure_font_scale(float scale)
{
	int size = (int)math::round(FONT_SIZE * scale);
	if (size != pixel_size) set_pixel_size(size);
}

fn void set_pixel_size(int size) @private
{
	pixel_size = size;
	reset_atlas();
	FontInfo* info = &faces[0].info;
	int advance;
	info.get_glyph_h_metrics(info.find_glyph_index('M'), &advance, null);
	char_width = max(1, (int)(advance * info.scale_for_pixel_height(size)));
}

fn void reset_atlas() @private
{
	platform::flush();
	glyphs.clear();
	atlas_cursor = { .y = 1 };
}

fn String? find_script_font(Char32 codepoint) @private
{
	String font_name;
	foreach (&script : SCRIPT_FONTS)
	{
		if (codepoint >= script.first && codepoint <= script.last) font_name = script.name;
	}
	if (!font_name) return NOT_FOUND~;
	foreach (dir : SCRIPT_FONT_DIRS)
	{
		String path = string::tformat("%s/%s", dir, font_name);
		if (file::exists(path)) return path;
	}
	return NOT_FOUND~;
}

fn Face*? find_face(Char32 codepoint) @private
{
	foreach (&face : faces)
	{
		if (face.info.find_glyph_index(codepoint)) return face;
	}
	return NOT_FOUND~;
}

fn Glyph load_glyph(Char32 codepoint) @private => @pool()
{
	foreach (path : FALLBACK_FONTS)
	{
		if (try find_face(codepoint)) break;
		load_face(path);
	}
	if (catch find_face(codepoint))
	{
		if (try path = find_script_font(codepoint)) load_face(path);
	}
	Face* face = find_face(codepoint) ?? &faces[0];
	FontInfo* info = &face.info;
	int index = info.find_glyph_index(codepoint) ?: info.find_glyph_index('?');

	float scale = info.scale_for_pixel_height(pixel_size);
	int x0, y0, x1, y1;
	info.get_glyph_bitmap_box(index, scale, scale, &x0, &y0, &x1, &y1);
	Glyph glyph;
	if (x1 > x0 && y1 > y0)
	{
		// A transparent border keeps filtering from reaching neighbouring glyphs.
		int width = x1 - x0 + 2;
		int height = y1 - y0 + 2;
		char[] coverage = mem::temp_array(char, (sz)width * height);
		info.make_glyph_bitmap(&coverage[width + 1], width - 2, height - 2, width, scale, scale, index);

		int ascent, descent, line_gap;
		info.get_v_metrics(&ascent, &descent, &line_gap);
		glyph = {
			.area = { ...allocate_area(width, height), width, height },
			.offset_x = x0 - 1,
			.offset_y = y0 - 1 + (int)(ascent * scale)
		};
		platform::upload_to_atlas(glyph.area, coverage);
	}
	glyphs[codepoint] = glyph;
	return glyph;
}

<* Resets the atlas when it is full. *>
fn int[<2>] allocate_area(int width, int height) @private
{
	if (atlas_cursor.x + width > platform::ATLAS_SIZE)
	{
		atlas_cursor.x = 0;
		atlas_cursor.y += atlas_cursor.row_height;
		atlas_cursor.row_height = 0;
	}
	if (atlas_cursor.y + height > platform::ATLAS_SIZE) reset_atlas();
	int[<2>] origin = { atlas_cursor.x, atlas_cursor.y };
	atlas_cursor.x += width;
	atlas_cursor.row_height = max(atlas_cursor.row_height, height);
	return origin;
}

fn void draw_char(Char32 codepoint, int x, int y, Color tint)
{
	if (codepoint == ' ' || codepoint == '\r' || codepoint == '\n') return;
	if (codepoint == '\t') codepoint = TAB_SYMBOL;
	Glyph glyph = glyphs[codepoint] ?? load_glyph(codepoint);
	if (!glyph.area.width) return;
	platform::draw_from_atlas(glyph.area, x + glyph.offset_x, y + scale_to_font(VERTICAL_OFFSET) + glyph.offset_y, tint);
}

<* Draws a tab that is `columns` wide as an arrow. *>
fn void draw_tab_guide(int x, int y, int columns, Color tint)
{
	for (int column = 0; column < columns - 1; column++) draw_char('-', x + column * char_width, y, tint);
	draw_char(TAB_ARROW, x + (columns - 1) * char_width, y, tint);
}

fn void draw_text(String text, int x, int y, Color tint)
{
	StringIterator letters = text.iterator();
	for (; try letter = letters.next(); x += char_width) draw_char(letter, x, y, tint);
}
