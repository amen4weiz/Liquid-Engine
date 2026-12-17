//! Read-only Wallpaper Engine PKGV and TEX containers. The host supplies bounded
//! byte ranges. No asset paths are opened and no scene code is evaluated here.
mod pixels;
use std::borrow::Cow;
use std::ffi::c_void;
use std::slice;

const MAX_HEADER: usize = 4 << 20;
const MAX_INPUT: usize = 160 << 20;
const MAX_PIXELS: usize = 8192 * 4096;

struct Cursor<'a>(&'a [u8]);

impl<'a> Cursor<'a> {
    fn bytes(&mut self, n: usize) -> Option<&'a [u8]> {
        let (head, tail) = self.0.split_at_checked(n)?;
        self.0 = tail;
        Some(head)
    }
    fn word(&mut self) -> Option<usize> {
        Some(u32::from_le_bytes(self.bytes(4)?.try_into().ok()?) as usize)
    }
    fn sized(&mut self, limit: usize) -> Option<&'a [u8]> {
        let n = self.word()?;
        if n == 0 || n > limit {
            return None;
        }
        self.bytes(n)
    }
}

struct Entry<'a> {
    path: &'a [u8],
    offset: usize,
    size: usize,
}

fn index(header: &[u8], file_len: usize) -> Option<Vec<Entry<'_>>> {
    let mut r = Cursor(header);
    let version = r.sized(8)?;
    if version.len() != 8
        || !version.starts_with(b"PKGV")
        || !version[4..].iter().all(u8::is_ascii_digit)
    {
        return None;
    }
    let count = r.word()?;
    if !(1..=32768).contains(&count) {
        return None;
    }
    let mut files = Vec::with_capacity(count);
    for _ in 0..count {
        let path = r.sized(1024)?;
        files.push(Entry {
            path,
            offset: r.word()?,
            size: r.word()?,
        });
    }
    let base = header.len() - r.0.len();
    let remaining = file_len.checked_sub(base)?;
    // The usual order is offset then size. Some exporters reverse the pair.
    let reversed = files.first()?.offset != 0 && files.first()?.size == 0;
    for file in &mut files {
        if reversed {
            std::mem::swap(&mut file.offset, &mut file.size);
        }
        if file.offset.checked_add(file.size)? > remaining {
            return None;
        }
        file.offset = base.checked_add(file.offset)?;
    }
    Some(files)
}

type IndexCallback = extern "C" fn(*mut c_void, *const u8, usize, usize, usize);

/// # Safety
/// `ptr` points to `len` readable bytes for the duration of this call. The
/// callback consumes the borrowed path synchronously and never retains it.
#[no_mangle]
pub unsafe extern "C" fn liquid_engine_pkg_index(
    ptr: *const u8,
    len: usize,
    file_len: usize,
    context: *mut c_void,
    emit: IndexCallback,
) -> i32 {
    if ptr.is_null() || len > MAX_HEADER || len > file_len {
        return 0;
    }
    let Some(entries) = index(slice::from_raw_parts(ptr, len), file_len) else {
        return 0;
    };
    for file in entries {
        emit(
            context,
            file.path.as_ptr(),
            file.path.len(),
            file.offset,
            file.size,
        );
    }
    1
}

enum Asset<'a> {
    Rgba(Cow<'a, [u8]>, usize, usize),
    Image(Cow<'a, [u8]>),
    Video(Cow<'a, [u8]>),
}

// TEXB stores images in descending mip order. Ignore lower resolutions,
// animation frames and shader/variant metadata after the first base image.
fn texture(data: &[u8]) -> Option<Asset<'_>> {
    let mut r = Cursor(data);
    if r.bytes(18)? != b"TEXV0005\0TEXI0001\0" {
        return None;
    }
    let format = r.word()?;
    r.bytes(12)?; // flags, allocated width, allocated height
    let content_w = r.word()?;
    let content_h = r.word()?;
    r.word()?; // color
    let version = match r.bytes(9)? {
        b"TEXB0001\0" => 1,
        b"TEXB0002\0" => 2,
        b"TEXB0003\0" => 3,
        b"TEXB0004\0" => 4,
        _ => return None,
    };
    if r.word()? == 0 {
        return None;
    }
    // FreeImage hint, often -1. Detect encoded images by signature instead.
    if version >= 3 {
        r.word()?;
    }
    let variants = if version >= 4 { r.word()? } else { 0 };
    if variants > 1024 {
        return None;
    }
    // Keep the base texture. Skip every variant's group, id, blend and
    // NUL-terminated property condition without parsing it as executable code.
    for _ in 0..variants {
        r.bytes(12)?;
        let end = r.0.iter().take(65536).position(|&b| b == 0)?;
        r.bytes(end + 1)?;
    }
    if !(1..=32).contains(&r.word()?) {
        return None;
    }
    let (w, h) = (r.word()?, r.word()?);
    if w > 16384 || h > 16384 || w * h > MAX_PIXELS {
        return None;
    }
    let (compression, raw_size) = if version >= 2 {
        (r.word()?, r.word()?)
    } else {
        (0, 0)
    };
    let stored = r.sized(MAX_INPUT)?;
    let payload = match compression {
        0 => Cow::Borrowed(stored),
        1 if raw_size > 0
            && raw_size <= MAX_PIXELS * 4
            && raw_size <= stored.len().saturating_mul(255) =>
        {
            Cow::Owned(pixels::lz4(stored, raw_size)?)
        }
        _ => return None,
    };

    if payload.get(4..8) == Some(b"ftyp") {
        return Some(Asset::Video(payload));
    }
    if payload.starts_with(b"\x89PNG\r\n\x1a\n")
        || payload.starts_with(b"\xff\xd8\xff")
        || payload.starts_with(b"GIF8")
        || payload.get(8..12) == Some(b"WEBP")
    {
        return Some(Asset::Image(payload));
    }
    if w == 0 || h == 0 {
        return None;
    }
    let mut rgba = match format {
        0 if payload.len() == w * h * 4 => payload,
        4 | 6 | 7 => Cow::Owned(pixels::dxt(&payload, format, w, h)?),
        // Scalar masks (R8) and two-channel displacement maps (RG8).
        // Keep both vector components intact until the effect is known.
        8 | 9 => {
            let channels = if format == 8 { 2 } else { 1 };
            if payload.len() != w * h * channels {
                return None;
            }
            let mut out = Vec::with_capacity(w * h * 4);
            for v in payload.chunks_exact(channels) {
                let rgb = if channels == 1 {
                    [v[0], v[0], v[0], 255]
                } else {
                    [v[0], v[1], 0, 255]
                };
                out.extend_from_slice(&rgb);
            }
            Cow::Owned(out)
        }
        _ => return None,
    };
    // Cropping is top-left; data outside the content rectangle is padding
    // introduced by block compression or the original texture allocation.
    let cw = if (1..=w).contains(&content_w) {
        content_w
    } else {
        w
    };
    let ch = if (1..=h).contains(&content_h) {
        content_h
    } else {
        h
    };
    if (w, h) != (cw, ch) {
        let buf = rgba.to_mut();
        if w != cw {
            for y in 1..ch {
                let start = y * w * 4;
                buf.copy_within(start..start + cw * 4, y * cw * 4);
            }
        }
        buf.truncate(cw * ch * 4);
    }
    Some(Asset::Rgba(rgba, cw, ch))
}

type AssetCallback = extern "C" fn(*mut c_void, i32, *const u8, usize, usize, usize);

/// # Safety
/// Same guarantees as `liquid_engine_pkg_index`. Data passed to the callback may be
/// temporary decompression storage. Copy it before returning.
#[no_mangle]
pub unsafe extern "C" fn liquid_engine_tex_decode(
    ptr: *const u8,
    len: usize,
    context: *mut c_void,
    emit: AssetCallback,
) {
    if ptr.is_null() || len > MAX_INPUT {
        return;
    }
    match texture(slice::from_raw_parts(ptr, len)) {
        Some(Asset::Rgba(bytes, w, h)) => emit(context, 0, bytes.as_ptr(), bytes.len(), w, h),
        Some(Asset::Image(bytes)) => emit(context, 1, bytes.as_ptr(), bytes.len(), 0, 0),
        Some(Asset::Video(bytes)) => emit(context, 2, bytes.as_ptr(), bytes.len(), 0, 0),
        None => (),
    }
}

#[cfg(test)]
mod tests;
