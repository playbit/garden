-- The host appends the packed UTF-8 cases as samples(i) in its temporary
-- source tree. Report every byte, including UTF-8 continuation bytes.
fn nibble c byte -> int = if c <= 57 then int c - 48 else int c - 87

fn octet s str, pos int -> int = nibble s[pos] * 16 + nibble s[pos + 1]

fn main = {
    var text = arr 512 byte
    var marks = arr 513 byte
    var ncase = 0
    var block = 0
    loop {
        let data = samples block
        if data.len == 0 then break
        var pos = 0
        while pos < data.len {
            let n = octet data pos * 256 + octet data (pos + 2)
            pos = pos + 4
            assert n <= text.len
            for i in 0..n {
                text[i] = byte (octet data pos)
                pos = pos + 2
            }
            std.text.linebreaks text[0..n] marks
            var result = buffer 513 byte
            for i in 0..n + 1 { push result (48 + marks[i]) }
            print "linebreak " ncase " " result "\n"
            ncase = ncase + 1
        }
        block = block + 1
    }
    print "linebreak cases " ncase "\n"
}
