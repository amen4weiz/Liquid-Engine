use super::Cursor;

fn run_length(input: &mut Cursor<'_>, value: u8) -> Option<usize> {
    let mut n = usize::from(value);
    if n == 15 {
        loop {
            let b = input.bytes(1)?[0];
            n = n.checked_add(usize::from(b))?;
            if b != 255 {
                break;
            }
        }
    }
    Some(n)
}

/// TEX compression 1 is an LZ4 block, not a frame. Overlapping matches
/// repeat the same pattern, including when distance == 1.
pub(super) fn lz4(source: &[u8], limit: usize) -> Option<Vec<u8>> {
    let mut input = Cursor(source);
    let mut out = Vec::new();
    out.try_reserve_exact(limit).ok()?;
    while !input.0.is_empty() {
        let token = input.bytes(1)?[0];
        let literals = run_length(&mut input, token >> 4)?;
        if literals > limit - out.len() {
            return None;
        }
        out.extend_from_slice(input.bytes(literals)?);
        if input.0.is_empty() {
            break;
        }
        let offset = u16::from_le_bytes(input.bytes(2)?.try_into().ok()?) as usize;
        let mut count = run_length(&mut input, token & 15)?.checked_add(4)?;
        if offset == 0 || offset > out.len() || count > limit - out.len() {
            return None;
        }
        let start = out.len() - offset;
        while count > 0 {
            let len = count.min(out.len() - start);
            out.extend_from_within(start..start + len);
            count -= len;
        }
    }
    (out.len() == limit).then_some(out)
}

fn rgb565(c: u16) -> [u8; 4] {
    let (r, g, b) = ((c >> 11) as u8, ((c >> 5) & 63) as u8, (c & 31) as u8);
    [
        (r << 3) | (r >> 2),
        (g << 2) | (g >> 4),
        (b << 3) | (b >> 2),
        255,
    ]
}

fn blend(a: u8, b: u8, i: u16, steps: u16) -> u8 {
    ((u16::from(a) * (steps - i) + u16::from(b) * i) / steps) as u8
}

fn alpha_table(block: &[u8]) -> [u8; 8] {
    let (a, b) = (block[0], block[1]);
    let steps = if a > b { 7 } else { 5 };
    let mut alpha = [a, b, 0, 0, 0, 0, 0, 255];
    for i in 1..steps {
        alpha[usize::from(i) + 1] = blend(a, b, i, steps);
    }
    alpha
}

/// DXT1/3/5 (BC1/2/3). DXT3 and DXT5 use four colors regardless of
/// endpoint order and encode the alpha block *before* the colors.
pub(super) fn dxt(source: &[u8], format: usize, w: usize, h: usize) -> Option<Vec<u8>> {
    let bytes = if format == 7 { 8 } else { 16 };
    let cols = w.div_ceil(4);
    if source.len() != cols * h.div_ceil(4) * bytes {
        return None;
    }
    let mut rgba = vec![0; w * h * 4];
    for (block_index, block) in source.chunks_exact(bytes).enumerate() {
        let (x, y) = (block_index % cols * 4, block_index / cols * 4);
        let color = &block[bytes - 8..];
        let c0 = u16::from_le_bytes(color[..2].try_into().ok()?);
        let c1 = u16::from_le_bytes(color[2..4].try_into().ok()?);
        let indices = u32::from_le_bytes(color[4..].try_into().ok()?);
        let mut palette = [rgb565(c0), rgb565(c1), [0; 4], [0; 4]];
        let steps = if format == 7 && c0 <= c1 { 2 } else { 3 };
        for i in 1..steps {
            for channel in 0..4 {
                palette[usize::from(i) + 1][channel] =
                    blend(palette[0][channel], palette[1][channel], i, steps);
            }
        }
        let alpha = u64::from_le_bytes(block[..8].try_into().ok()?);
        let table = alpha_table(block);
        for row in 0..4.min(h - y) {
            for col in 0..4.min(w - x) {
                let i = row * 4 + col;
                let mut pixel = palette[((indices >> (2 * i)) & 3) as usize];
                if format == 6 {
                    pixel[3] = ((alpha >> (4 * i)) & 15) as u8 * 17;
                }
                if format == 4 {
                    pixel[3] = table[((alpha >> (16 + 3 * i)) & 7) as usize];
                }
                let start = ((y + row) * w + x + col) * 4;
                rgba[start..start + 4].copy_from_slice(&pixel);
            }
        }
    }
    Some(rgba)
}
