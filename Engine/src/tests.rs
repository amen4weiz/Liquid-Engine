use super::*;

fn words(out: &mut Vec<u8>, values: &[u32]) {
    for value in values {
        out.extend(value.to_le_bytes());
    }
}

fn tex(format: u32, version: u8, packed: &[u8], raw_length: u32) -> Vec<u8> {
    let mut bytes = b"TEXV0005\0TEXI0001\0".to_vec();
    words(&mut bytes, &[format, 0, 4, 4, 3, 2, 0]);
    bytes.extend(format!("TEXB000{version}\0").as_bytes());
    words(&mut bytes, &[1]);
    if version >= 3 {
        words(&mut bytes, &[u32::MAX]);
    }
    if version >= 4 {
        words(&mut bytes, &[0]);
    }
    words(&mut bytes, &[1, 4, 4]);
    if version >= 2 {
        words(&mut bytes, &[(raw_length > 0) as u32, raw_length]);
    }
    words(&mut bytes, &[packed.len() as u32]);
    bytes.extend(packed);
    bytes
}

#[test]
fn pkg_offsets_and_truncation() {
    let mut header = b"\x08\0\0\0PKGV0023".to_vec();
    words(&mut header, &[2, 1]);
    header.push(b'a');
    words(&mut header, &[0, 8, 1]);
    header.push(b'b');
    words(&mut header, &[8, 6]);
    let size = header.len() + 14;
    let entries = index(&header, size).unwrap();
    assert_eq!(entries[0].offset, header.len());
    assert_eq!(entries[1].offset, size - 6);
    assert!(index(&header, size - 1).is_none());
    for end in 0..header.len() {
        assert!(index(&header[..end], size).is_none());
    }
}

#[test]
fn lz4_overlap_and_invalid_references() {
    assert_eq!(
        pixels::lz4(b"\x24ab\x02\0\x50cdefg", 15).unwrap(),
        b"abababababcdefg"
    );
    assert!(pixels::lz4(b"\x10a\0\0", 5).is_none());
    assert!(pixels::lz4(b"\x10a\x02\0", 5).is_none());
    assert!(pixels::lz4(b"\x1fa\x01\0\xff\xff\0", 5).is_none());
}

#[test]
fn compression_crop_and_mip_bounds() {
    for version in 1..=4 {
        let block = [0x00, 0xf8, 0, 0, 0, 0, 0, 0];
        let packed = [vec![0x80], block.to_vec()].concat();
        let data = if version == 1 {
            tex(7, version, &block, 0)
        } else {
            tex(7, version, &packed, 8)
        };
        let Some(Asset::Rgba(bytes, w, h)) = texture(&data) else {
            panic!()
        };
        assert_eq!((w, h), (3, 2));
        assert_eq!(&*bytes, [255, 0, 0, 255].repeat(6));
        for n in 0..data.len() {
            assert!(texture(&data[..n]).is_none());
        }
    }
    let bad = tex(7, 2, &[0x01], u32::MAX);
    assert!(texture(&bad).is_none());
}

#[test]
fn alpha_and_color_indices() {
    let bc1 = [0, 0, 255, 255, 255, 255, 255, 255];
    assert_eq!(pixels::dxt(&bc1, 7, 1, 1).unwrap(), [0, 0, 0, 0]);
    let bc2 = [[0x99; 8], bc1].concat();
    assert_eq!(pixels::dxt(&bc2, 6, 1, 1).unwrap(), [170, 170, 170, 153]);
    let bc3 = [[255, 0, 7, 0, 0, 0, 0, 0], bc1].concat();
    assert_eq!(pixels::dxt(&bc3, 4, 1, 1).unwrap(), [170, 170, 170, 36]);
    assert!(pixels::dxt(&bc3, 4, 5, 4).is_none());
}

#[test]
fn variant_records_preserve_base_image() {
    let mut base = tex(0, 4, b"\0\0\0\x18ftypisom", 0);
    let mut options = vec![];
    words(&mut options, &[2, 1, 1, 2]);
    options.extend(b"{}\0");
    words(&mut options, &[1, 2, 2]);
    options.extend(b"{}\0");
    let start = base.windows(4).position(|w| w == b"TEXB").unwrap() + 17;
    base.splice(start..start + 4, options);
    assert!(matches!(texture(&base), Some(Asset::Video(_))));
}

#[test]
fn recognizes_embedded_images_and_video() {
    let jpeg = tex(0, 3, b"\xff\xd8\xff\xe0", 0);
    assert!(matches!(texture(&jpeg), Some(Asset::Image(_))));
    let video = tex(0, 4, b"\0\0\0\x18ftypisom", 0);
    assert!(matches!(texture(&video), Some(Asset::Video(_))));
}

#[test]
fn scalar_and_vector_effect_masks() {
    for (format, input, pixel) in [
        (9, vec![192; 16], [192, 192, 192, 255]),
        (8, [32, 127].repeat(16), [32, 127, 0, 255]),
    ] {
        let packed = [vec![0xf0, (input.len() - 15) as u8], input.clone()].concat();
        for data in [
            tex(format, 4, &input, 0),
            tex(format, 4, &packed, input.len() as u32),
        ] {
            let Some(Asset::Rgba(bytes, w, h)) = texture(&data) else {
                panic!()
            };
            assert_eq!((w, h), (3, 2));
            assert_eq!(&*bytes, pixel.repeat(6));
        }
        assert!(texture(&tex(format, 4, &input[1..], 0)).is_none());
    }
}
