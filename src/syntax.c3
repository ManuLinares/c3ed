<* Colors for C3 code, from the lexer of c3ls. *>
module c3ed::syntax;
import std, analyzer, c3ed::config;

enum TokenType : (Color color)
{
	DEFAULT        { { 226, 232, 240, 255 } },
	KEYWORD        { { 255, 123, 114, 255 } },
	TYPE           { { 126, 231, 135, 255 } },
	ATTRIBUTE      { { 255, 166, 87, 255 } },
	DIRECTIVE      { { 255, 123, 114, 255 } },
	BUILTIN        { { 210, 168, 255, 255 } },
	FUNCTION       { { 210, 168, 255, 255 } },
	NUMBER         { { 121, 192, 255, 255 } },
	STRING_LITERAL { { 165, 214, 255, 255 } },
	COMMENT        { { 139, 148, 158, 255 } },
	CONTRACT       { { 165, 180, 198, 255 } },
	OPERATOR       { { 255, 123, 114, 255 } },
	DELIMITER      { { 201, 209, 217, 255 } },
}

<* A comment, contract or string over several lines. *>
struct LongToken
{
	BytePos start;
	<* Past its last byte. *>
	BytePos end;
}

struct CodeScanner
{
	AnalyzerContext context;
	Lexer lexer;
}

fn void CodeScanner.init(&self, String text)
{
	self.context.allocator = tmem;
	self.lexer.init(&self.context, text);
}

<* The next token. A contract is a single one. *>
fn Token CodeScanner.next(&self)
{
	Token token = lexer::next(&self.lexer);
	while (token.kind == EOF && !self.is_at_end())
	{
		// The lexer stops at a zero byte.
		lexer::advance(&self.lexer);
		token = lexer::next(&self.lexer);
	}
	if (token.kind == DOCS_START)
	{
		lexer::lex_contract(&self.lexer);
		self.lexer.tokens.clear();
		token.len = (uint)(self.lexer.buffer.ptr + self.lexer.index - token.text);
	}
	return token;
}

fn bool CodeScanner.is_at_end(&self) => self.lexer.index >= self.lexer.buffer.len;

<* Sets the type of every byte of `text`. *>
fn void get_types(String text, TokenType[] types) => @pool()
{
	types[..] = DEFAULT;
	CodeScanner scanner;
	scanner.init(text);
	TokenKind previous = EOF;
	Token token = scanner.next();
	while (token.kind != EOF)
	{
		Token next = scanner.next();
		TokenType type = previous == BUILTIN ? BUILTIN : get_type(token, next.kind == LPAREN);
		types[token.text - text.ptr:token.len] = type;
		previous = token.kind;
		token = next;
	}
}

fn TokenType get_type(Token token, bool is_call) @private
{
	TokenKind kind = token.kind;
	switch (kind)
	{
		case LINE_COMMENT:
		case BLOCK_COMMENT:
			return COMMENT;
		case DOCS_START:
			return CONTRACT;
		case STRING_LITERAL:
		case CHAR_LITERAL:
		case BYTES_LITERAL:
			return STRING_LITERAL;
		case TYPE_IDENT:
		case CONST_IDENT:
		case CT_TYPE_IDENT:
			return TYPE;
		case AT_IDENT:
		case AT_TYPE_IDENT:
		case AT_CONST_IDENT:
			return ATTRIBUTE;
		case BUILTIN:
			return BUILTIN;
		case IDENT:
			return is_call ? FUNCTION : DEFAULT;
		case EOS:
		case COMMA:
		case DOT:
		case LBRACE:
		case RBRACE:
		case LBRACKET:
		case RBRACKET:
		case LPAREN:
		case RPAREN:
			return DELIMITER;
		case ERROR:
			// A literal without its end.
			return token.text[0].is_digit() ? NUMBER : get_long_type(token.text[0]);
		default:
			break;
	}
	switch
	{
		case kind.is_int_literal() || kind.is_float_literal():
			return NUMBER;
		case kind.is_base_type():
			return TYPE;
		case kind.is_keyword():
			return KEYWORD;
		case kind.is_identifier():
			return DEFAULT;
		case kind.ordinal >= TokenKind.CT_ASSERT.ordinal && kind.ordinal <= TokenKind.CT_VAARG.ordinal:
			return DIRECTIVE;
		default:
			return OPERATOR;
	}
}

<* The type of a long token by its first byte. *>
fn TokenType get_long_type(char first)
{
	switch (first)
	{
		case '/':  return COMMENT;
		case '<':  return CONTRACT;
		case '"':
		case '\'':
		case '`':
		case 'b':
		case 'x':  return STRING_LITERAL;
		default:   return OPERATOR;
	}
}
