/// Status bar format string expander.
///
/// Provides printf-like format specifiers for customizable status bars.
/// The formatter operates in a single left-to-right pass, writing directly
/// to a writer to avoid allocation.
///
/// Copyright: dd86k <dd@dax.moe>
/// License: MIT
/// Authors: $(LINK2 https://github.com/dd86k, dd86k)
module status;

import std.format : sformat;
import std.system : Endian;
import os.path : displayName;

import ddhx.formatting;
import ddhx.charset : Charset, ASCII;

/// Buffer-backed writer for formatting into a char[] slice, it's "write-and-forget".
/// This is used by report_position to format into g_messagebuf, it's "write-and-retain".
struct SliceWriter
{
    char[] buf;
    size_t pos;
    
    void put(char c)
    {
        if (pos < buf.length)
            buf[pos++] = c;
    }
    
    void put(scope const(char)[] s)
    {
        foreach (ch; s)
            put(ch);
    }
    
    void repeat(char c, size_t n)
    {
        foreach (_; 0 .. n)
            put(c);
    }
    
    size_t length() const { return pos; }
}

/// Expand a status format string into a writer, stopping at maxCols.
///
/// Params:
///   writer   = Writer to output into (by ref)
///   fmt      = The format string (e.g., "%e %m | %t | %c | %p")
///   session  = Session pointer for accessing all state
///   sel      = Pre-computed selection
///   maxCols  = Terminal width; stop writing when reached
/// Returns: Number of columns written.
int formatStatus(Writer, Session, Selection)(ref Writer writer, const(char)[] fmt,
    Session* session, Selection sel, int maxCols)
{
    int col;
    size_t i;
    while (i < fmt.length && col < maxCols)
    {
        if (fmt[i] != '%')
        {
            writer.put(fmt[i]);
            col++;
            i++;
            continue;
        }

        // '%' found
        if (++i >= fmt.length)
        {
            // Trailing '%', output literally
            writer.put('%');
            col++;
            break;
        }

        // Parse optional flags and width: [-0]*[0-9]*
        // NOTE: Like printf, - wins over 0
        bool leftAlign;
        bool zeroPad;
        int width;

        for (; i < fmt.length; i++)
        {
            if (fmt[i] == '-')
                leftAlign = true;
            else if (fmt[i] == '0')
                zeroPad = true;
            else
                break;
        }

        while (i < fmt.length && fmt[i] >= '0' && fmt[i] <= '9')
        {
            width = width * 10 + (fmt[i] - '0');
            i++;
        }

        if (i >= fmt.length)
        {
            // Trailing '%' with width but no specifier
            writer.put('%');
            col++;
            break;
        }

        const(char)[] result = resolveSpecifier(fmt, i, session, sel);

        // Pad and write result, respecting maxCols
        int pad = (width > cast(int)result.length) ? width - cast(int)result.length : 0;

        if (!leftAlign)
        {
            // Right-align: pad first
            foreach (_; 0 .. pad)
            {
                if (col >= maxCols) break;
                writer.put(zeroPad ? '0' : ' ');
                col++;
            }
        }

        foreach (ch; result)
        {
            if (col >= maxCols) break;
            writer.put(ch);
            col++;
        }

        if (leftAlign)
        {
            // Left-align: pad after
            foreach (_; 0 .. pad)
            {
                if (col >= maxCols) break;
                writer.put(' ');
                col++;
            }
        }
    }

    return col;
}

private const(char)[] resolveSpecifier(Session, Selection)(const(char)[] fmt, ref size_t i,
    Session* session, Selection sel)
{
    __gshared char[64] tmpbuf;
    __gshared ElementText abuf0;
    __gshared ElementText abuf1;
    
    char c = fmt[i++];
    
    switch (c) {
    case '%': // literal '%'
        return "%";

    case 'f': // target basename
        string target = session.target;
        if (target is null || target.length == 0)
            return "(new buffer)";
        return displayName(target);

    case 'F': // target path
        string target = session.target;
        if (target is null || target.length == 0)
            return "(new buffer)";
        return target;

    case 's': // document size in decimal
        return sformat(tmpbuf, "%d", session.editor.size());

    case 'S': // document size in human binary size
        return humanSize(tmpbuf, session.editor.size());

    case 'm': // current writing mode
        return writingModeToString(session.rc.writemode);

    case 'e': // edited indicator
        return session.editor.edited() ? "*" : " ";

    case 'p': // current address position in current address type
        AddressFormatter af = void;
        af.change(session.rc.address_type);
        return af.textual(abuf0, session.position_cursor, 1);

    case 'P': // document size in current address
        AddressFormatter af = void;
        af.change(session.rc.address_type);
        return af.textual(abuf0, session.editor.size(), 1);

    case 'q': // position in document as percent
        long sz = session.editor.size();
        if (sz == 0) return "0.000";
        double q = cast(double)session.position_cursor / sz * 100;
        return sformat(tmpbuf, "%0.3f", q);

    case 'd': // current address position in decimal
        AddressFormatter af = void;
        af.change(AddressType.dec);
        return af.textual(abuf0, session.position_cursor, 1);

    case 'h': // current address position in hexadecimal
        AddressFormatter af = void;
        af.change(AddressType.hex);
        return af.textual(abuf0, session.position_cursor, 1);

    case 'o': // current address position in octal
        AddressFormatter af = void;
        af.change(AddressType.oct);
        return af.textual(abuf0, session.position_cursor, 1);

    case 'v': // selection length in bytes
        return sformat(tmpbuf, "%d", sel.length);

    case 'V': // selection range formatted in current address type
        AddressFormatter af = void;
        af.change(session.rc.address_type);
        auto s = af.textual(abuf0, sel.start, 1);
        auto e = af.textual(abuf1, sel.end, 1);
        return sformat(tmpbuf, "%s-%s", s, e);

    case 'c': // character set
        return session.rc.charset.id;

    case 't': // data type
        return dataTypeToString(session.rc.data_type);

    case 'E': // endian
        return endianName(session.rc.endian);

    case 'O': // endian at the cursor, the field's in brackets when it differs
        static if (__traits(hasMember, Session, "field_endian"))
        {
            Endian field = void;
            if (session.field_endian(field) && field != session.rc.endian)
                return sformat(tmpbuf, "%s[%s]", endianName(session.rc.endian), endianName(field));
        }
        return endianName(session.rc.endian);

    case 'B': // name of the bookmark under the cursor
        return bookmarkName(session.bookmarks, session.position_cursor);

    default:
        // Unknown specifier: pass through literally
        tmpbuf[0] = '%';
        tmpbuf[1] = c;
        return cast(const(char)[])tmpbuf[0 .. 2];
    }
}

/// "LE" or "BE".
private string endianName(Endian endian)
{
    return endian == Endian.littleEndian ? "LE" : "BE";
}

/// Name of the first named bookmark covering pos in an address-sorted list, or "".
private string bookmarkName(Bookmark)(const(Bookmark)[] bookmarks, long pos)
{
    foreach (ref const(Bookmark) b; bookmarks)
    {
        if (b.address > pos) // sorted: rest is past us
            break;
        if (b.name.length && pos < b.address + b.length)
            return b.name;
    }
    return "";
}

private const(char)[] humanSize(char[] buf, long size)
{
    static immutable string[] suffixes = ["B", "K", "M", "G", "T", "P"];

    if (size < 0)
        return sformat(buf, "%d", size);

    double val = cast(double)size;
    size_t si = 0;

    while (val >= 1024.0 && si + 1 < suffixes.length)
    {
        val /= 1024.0;
        si++;
    }

    if (si == 0)
        return sformat(buf, "%d%s", size, suffixes[0]);

    // Show one decimal place
    return sformat(buf, "%.1f%s", val, suffixes[si]);
}
unittest
{
    char[64] buf;

    assert(humanSize(buf, 0) == "0B");
    assert(humanSize(buf, 512) == "512B");
    assert(humanSize(buf, 1024) == "1.0K");
    assert(humanSize(buf, 1536) == "1.5K");
    assert(humanSize(buf, 1048576) == "1.0M");
    assert(humanSize(buf, 1572864) == "1.5M");
    assert(humanSize(buf, 1073741824) == "1.0G");
}

// Test helpers - lightweight stand-ins for Session/Selection to avoid
// circular imports with ddhx module.
version(unittest)
{
    private struct TestEditor
    {
        long _size;
        bool _edited;
        long size() { return _size; }
        bool edited() { return _edited; }
    }

    private struct TestRC
    {
        AddressType address_type = AddressType.hex;
        DataType data_type = DataType(BaseType.u8, Format.hex);
        immutable(Charset)* charset = &ASCII;
        WritingMode writemode = WritingMode.overwrite;
        Endian endian = Endian.littleEndian;
    }

    private struct TestBookmark
    {
        long address, length;
        string name;
    }

    private struct TestSession
    {
        TestRC rc;
        TestEditor editor;
        TestBookmark[] bookmarks;
        string target;
        long position_cursor;
    }

    private struct TestSelection
    {
        long start, end, length;
    }

    private string sliceResult(ref SliceWriter sw)
    {
        return cast(string)sw.buf[0 .. sw.pos];
    }
}

// Literal text passthrough
unittest
{
    char[128] buf;
    SliceWriter sw = SliceWriter(buf);
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    formatStatus(sw, "hello world", &session, sel, 80);
    assert(sliceResult(sw) == "hello world");
}

// Percent escape
unittest
{
    char[128] buf;
    SliceWriter sw = SliceWriter(buf);
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    formatStatus(sw, "100%%", &session, sel, 80);
    assert(sliceResult(sw) == "100%");
}

// Unknown specifier passes through
unittest
{
    char[128] buf;
    SliceWriter sw = SliceWriter(buf);
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    formatStatus(sw, "%z", &session, sel, 80);
    assert(sliceResult(sw) == "%z");
}

// File info specifiers
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(1536, false);
    session.target = "/home/user/test.bin";
    TestSelection sel;

    // %f - basename
    sw = SliceWriter(buf);
    formatStatus(sw, "%f", &session, sel, 80);
    assert(sliceResult(sw) == "test.bin");

    // %F - full path
    sw = SliceWriter(buf);
    formatStatus(sw, "%F", &session, sel, 80);
    assert(sliceResult(sw) == "/home/user/test.bin");

    // %s - size in bytes
    sw = SliceWriter(buf);
    formatStatus(sw, "%s", &session, sel, 80);
    assert(sliceResult(sw) == "1536");

    // %S - human size
    sw = SliceWriter(buf);
    formatStatus(sw, "%S", &session, sel, 80);
    assert(sliceResult(sw) == "1.5K");
}

// %f/%F with no target
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(0, false);
    TestSelection sel;

    sw = SliceWriter(buf);
    formatStatus(sw, "%f", &session, sel, 80);
    assert(sliceResult(sw) == "(new buffer)");

    sw = SliceWriter(buf);
    formatStatus(sw, "%F", &session, sel, 80);
    assert(sliceResult(sw) == "(new buffer)");
}

// Editor state specifiers
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    // %e - not edited
    sw = SliceWriter(buf);
    formatStatus(sw, "%e", &session, sel, 80);
    assert(sliceResult(sw) == " ");

    // %e - edited
    session.editor._edited = true;
    sw = SliceWriter(buf);
    formatStatus(sw, "%e", &session, sel, 80);
    assert(sliceResult(sw) == "*");

    // %m - writing mode
    sw = SliceWriter(buf);
    formatStatus(sw, "%m", &session, sel, 80);
    assert(sliceResult(sw) == "OVR");

    session.rc.writemode = WritingMode.readonly;
    sw = SliceWriter(buf);
    formatStatus(sw, "%m", &session, sel, 80);
    assert(sliceResult(sw) == "R/O");
}

// Cursor position specifiers
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(4096, false);
    session.position_cursor = 255;
    TestSelection sel;

    // %p - current address mode (default hex)
    sw = SliceWriter(buf);
    formatStatus(sw, "%p", &session, sel, 80);
    assert(sliceResult(sw) == "ff");

    // %d - decimal
    sw = SliceWriter(buf);
    formatStatus(sw, "%d", &session, sel, 80);
    assert(sliceResult(sw) == "255");

    // %h - hex
    sw = SliceWriter(buf);
    formatStatus(sw, "%h", &session, sel, 80);
    assert(sliceResult(sw) == "ff");

    // %o - octal
    sw = SliceWriter(buf);
    formatStatus(sw, "%o", &session, sel, 80);
    assert(sliceResult(sw) == "377");

    // %p with decimal address mode
    session.rc.address_type = AddressType.dec;
    sw = SliceWriter(buf);
    formatStatus(sw, "%p", &session, sel, 80);
    assert(sliceResult(sw) == "255");
}

// Charset and data type
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    // %c - charset
    sw = SliceWriter(buf);
    formatStatus(sw, "%c", &session, sel, 80);
    assert(sliceResult(sw) == "ascii");

    // %t - data type
    sw = SliceWriter(buf);
    formatStatus(sw, "%t", &session, sel, 80);
    assert(sliceResult(sw) == "x8");

    // %E - endian
    sw = SliceWriter(buf);
    formatStatus(sw, "%E", &session, sel, 80);
    assert(sliceResult(sw) == "LE");

    session.rc.endian = Endian.bigEndian;
    sw = SliceWriter(buf);
    formatStatus(sw, "%E", &session, sel, 80);
    assert(sliceResult(sw) == "BE");
}

// %O - endian at the cursor
unittest
{
    // Session giving the cursor a field order, like a structure overlay
    static struct FieldSession
    {
        TestRC rc;
        TestEditor editor;
        TestBookmark[] bookmarks;
        string target;
        long position_cursor;
        bool inField;
        Endian order;

        bool field_endian(out Endian endian)
        {
            endian = order;
            return inField;
        }
    }

    char[128] buf;
    SliceWriter sw;
    TestSelection sel;

    // No hook: same as %E
    TestSession plain;
    sw = SliceWriter(buf);
    formatStatus(sw, "%O", &plain, sel, 80);
    assert(sliceResult(sw) == "LE");

    FieldSession session;
    sw = SliceWriter(buf);
    formatStatus(sw, "%O", &session, sel, 80);
    assert(sliceResult(sw) == "LE");

    // Field agrees with the document
    session.inField = true;
    session.order = Endian.littleEndian;
    sw = SliceWriter(buf);
    formatStatus(sw, "%O", &session, sel, 80);
    assert(sliceResult(sw) == "LE");

    session.order = Endian.bigEndian;
    sw = SliceWriter(buf);
    formatStatus(sw, "%O", &session, sel, 80);
    assert(sliceResult(sw) == "LE[BE]");

    session.rc.endian = Endian.bigEndian;
    session.order = Endian.littleEndian;
    sw = SliceWriter(buf);
    formatStatus(sw, "%-8O|", &session, sel, 80);
    assert(sliceResult(sw) == "BE[LE]  |");
}

// Bookmark name under the cursor
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(100, false);
    session.bookmarks = [
        TestBookmark(0, 32, "header"),
        TestBookmark(4, 4, null),
        TestBookmark(40, 8, "table"),
    ];
    TestSelection sel;

    session.position_cursor = 5; // unnamed inner bookmark, outer one named
    sw = SliceWriter(buf);
    formatStatus(sw, "[%B]", &session, sel, 80);
    assert(sliceResult(sw) == "[header]");

    session.position_cursor = 47;
    sw = SliceWriter(buf);
    formatStatus(sw, "[%B]", &session, sel, 80);
    assert(sliceResult(sw) == "[table]");

    session.position_cursor = 32; // past the end of the first one
    sw = SliceWriter(buf);
    formatStatus(sw, "[%B]", &session, sel, 80);
    assert(sliceResult(sw) == "[]");
}

// Selection specifiers
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(4096, false);
    TestSelection sel = TestSelection(16, 255, 240);

    // %v - selection length
    sw = SliceWriter(buf);
    formatStatus(sw, "%v", &session, sel, 80);
    assert(sliceResult(sw) == "240");

    // %V - selection range (hex by default)
    sw = SliceWriter(buf);
    formatStatus(sw, "%V", &session, sel, 80);
    assert(sliceResult(sw) == "10-ff");
}

// Default format strings replicate current behavior
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(65536, false);
    session.position_cursor = 0;
    TestSelection sel;

    // Normal status bar default
    sw = SliceWriter(buf);
    formatStatus(sw, "%e %m | %t | %c | %p", &session, sel, 80);
    assert(sliceResult(sw) == "  OVR | x8 | ascii | 0");

    // Selection default
    sel = TestSelection(0, 255, 256);
    sw = SliceWriter(buf);
    formatStatus(sw, "SEL: %V (%v Bytes)", &session, sel, 80);
    assert(sliceResult(sw) == "SEL: 0-ff (256 Bytes)");

    // Report default
    sw = SliceWriter(buf);
    formatStatus(sw, "%d / %s B", &session, sel, 80);
    assert(sliceResult(sw) == "0 / 65536 B");
}

// maxCols truncation
unittest
{
    char[128] buf;
    SliceWriter sw = SliceWriter(buf);
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    int written = formatStatus(sw, "hello world", &session, sel, 5);
    assert(sliceResult(sw) == "hello");
    assert(written == 5);
}

// Trailing percent
unittest
{
    char[128] buf;
    SliceWriter sw = SliceWriter(buf);
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    formatStatus(sw, "test%", &session, sel, 80);
    assert(sliceResult(sw) == "test%");
}

// Percent position in document
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(1000, false);
    TestSelection sel;

    // 0% - start of file
    session.position_cursor = 0;
    sw = SliceWriter(buf);
    formatStatus(sw, "%q", &session, sel, 80);
    assert(sliceResult(sw) == "0.000");

    // 50%
    session.position_cursor = 500;
    sw = SliceWriter(buf);
    formatStatus(sw, "%q", &session, sel, 80);
    assert(sliceResult(sw) == "50.000");

    // 100%
    session.position_cursor = 1000;
    sw = SliceWriter(buf);
    formatStatus(sw, "%q", &session, sel, 80);
    assert(sliceResult(sw) == "100.000");

    // Empty file
    session.editor = TestEditor(0, false);
    session.position_cursor = 0;
    sw = SliceWriter(buf);
    formatStatus(sw, "%q", &session, sel, 80);
    assert(sliceResult(sw) == "0.000");
}

// Width specifier - right-align (default)
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(4096, false);
    session.position_cursor = 255;
    TestSelection sel;

    // %10p - right-align hex position in 10 chars
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%10p", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "        ff");

    // No padding when result is wider than width
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%1p", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "ff");

    // Width 0 means no padding
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%0p", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "ff");
}

// Zero flag
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(4096, false);
    session.position_cursor = 255;
    TestSelection sel;

    sw = SliceWriter(buf);
    formatStatus(sw, "%08p", &session, sel, 80);
    assert(sliceResult(sw) == "000000ff");

    // - wins over 0
    sw = SliceWriter(buf);
    formatStatus(sw, "%-08p|", &session, sel, 80);
    assert(sliceResult(sw) == "ff      |");

    sw = SliceWriter(buf);
    formatStatus(sw, "%0-8p|", &session, sel, 80);
    assert(sliceResult(sw) == "ff      |");

    // Flag alone, no width
    sw = SliceWriter(buf);
    formatStatus(sw, "%0p", &session, sel, 80);
    assert(sliceResult(sw) == "ff");
}

// Width specifier - left-align
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(4096, false);
    session.position_cursor = 255;
    TestSelection sel;

    // %-10p - left-align hex position in 10 chars
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%-10p", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "ff        ");

    // Left-align with exact width
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%-2p", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "ff");
}

// Width with various specifiers
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    // %5m - right-align mode
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%5m", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "  OVR");

    // %-5m - left-align mode
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%-5m", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "OVR  ");

    // %-10f - left-align filename
    session.target = "test.bin";
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%-10f|", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "test.bin  |");
}

// Width respects maxCols truncation
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    // Right-aligned padding truncated by maxCols
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%10m", &session, sel, 5) == 5);
    assert(sliceResult(sw) == "     ");

    // Left-aligned content + padding truncated by maxCols
    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%-10m", &session, sel, 5) == 5);
    assert(sliceResult(sw) == "OVR  ");
}

// Trailing '%' with width but no specifier
unittest
{
    char[128] buf;
    SliceWriter sw = SliceWriter(buf);
    TestSession session;
    session.editor = TestEditor(100, false);
    TestSelection sel;

    assert(formatStatus(sw, "test%10", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "test%");
}

// Width combined in full format string
unittest
{
    char[128] buf;
    SliceWriter sw;
    TestSession session;
    session.editor = TestEditor(4096, false);
    session.position_cursor = 255;
    TestSelection sel;

    sw = SliceWriter(buf);
    assert(formatStatus(sw, "%-5m|%10p", &session, sel, 80) < 80);
    assert(sliceResult(sw) == "OVR  |        ff");
}
