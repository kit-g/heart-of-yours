//! A backup only its owner opens: sealed under a recovery key that the person
//! keeps on paper or in a password manager, so what is stored with someone
//! else (a server) is of no use to them.
//!
//! **The recovery key** is 32 random bytes. People copy it by hand, so it is
//! written in Crockford's base32 (no I, L, O or U; case and separators don't
//! matter; O reads as 0, I and L as 1), in groups of five, with two check
//! bytes at its end: the first two bytes of SHA-256 over a fixed label and
//! the key. A mistyped key is told from a wrong one before anything is tried
//! with it.
//!
//! **A backup** is one version byte, a random 24-byte nonce and
//! XChaCha20-Poly1305 ciphertext. The cipher's key is HMAC-SHA256 of a fixed
//! label under the recovery key, so the recovery key itself never keys a
//! cipher and a later format can derive another. The version byte and the
//! caller's context are the associated data: a backup opens only as the
//! version it says it is, and only for what it was sealed for (whose it is,
//! which revision), so one stored in another's place won't open.

use chacha20poly1305::aead::{Aead, Payload};
use chacha20poly1305::{KeyInit, XChaCha20Poly1305, XNonce};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

/// The only format there is so far.
pub const VERSION: u8 = 1;

const NONCE: usize = 24;
const CHECK: usize = 2;
const GROUP: usize = 5;
const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const KEY_LABEL: &[u8] = b"sealbox/recovery-key/v1";
const CIPHER_LABEL: &[u8] = b"sealbox/backup/v1";

/// Why a backup didn't open.
#[derive(Debug, PartialEq, Eq)]
pub enum Unopened {
    /// Written by a later version of this library than this one reads.
    Version(u8),
    /// A wrong key, a wrong context, or anything altered or cut short.
    WontOpen,
}

pub fn new_key() -> [u8; 32] {
    crate::random()
}

fn check(key: &[u8; 32]) -> [u8; CHECK] {
    let digest = Sha256::new()
        .chain_update(KEY_LABEL)
        .chain_update(key)
        .finalize();
    [digest[0], digest[1]]
}

/// The key as a person copies it: 55 characters in eleven groups of five.
pub fn format(key: &[u8; 32]) -> String {
    let bytes = [key.as_slice(), &check(key)].concat();
    let mut text = String::new();
    let (mut buffer, mut bits, mut written) = (0u32, 0u32, 0usize);
    let mut push = |text: &mut String, index: u32| {
        if written > 0 && written % GROUP == 0 {
            text.push('-');
        }
        text.push(ALPHABET[index as usize] as char);
        written += 1;
    };
    for byte in bytes {
        buffer = (buffer << 8) | u32::from(byte);
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            push(&mut text, (buffer >> bits) & 31);
        }
    }
    if bits > 0 {
        push(&mut text, (buffer << (5 - bits)) & 31);
    }
    text
}

/// The key a person typed, however they spaced or cased it. `None` for
/// anything that isn't one: a wrong length, a character outside the alphabet,
/// or check bytes that don't match, which is what a typo looks like.
pub fn parse(text: &str) -> Option<[u8; 32]> {
    let mut bytes = Vec::with_capacity(32 + CHECK);
    let (mut buffer, mut bits, mut count) = (0u32, 0u32, 0usize);
    for character in text.chars() {
        let value = match character.to_ascii_uppercase() {
            ' ' | '-' | '\n' | '\r' | '\t' => continue,
            'O' => 0,
            'I' | 'L' => 1,
            other => ALPHABET.iter().position(|each| *each as char == other)? as u32,
        };
        count += 1;
        buffer = (buffer << 5) | value;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            bytes.push(((buffer >> bits) & 0xff) as u8);
        }
    }
    // 34 bytes are 272 bits: 55 characters, the last carrying three spare
    // bits that are always zero
    let spare = buffer & ((1 << bits) - 1);
    if count != 55 || bytes.len() != 32 + CHECK || spare != 0 {
        return None;
    }
    let key: [u8; 32] = bytes[..32].try_into().ok()?;
    (check(&key) == bytes[32..]).then_some(key)
}

fn cipher(key: &[u8; 32]) -> XChaCha20Poly1305 {
    let mut mac = <Hmac<Sha256> as hmac::KeyInit>::new_from_slice(key).expect("HMAC takes any key");
    mac.update(CIPHER_LABEL);
    let derived = mac.finalize().into_bytes();
    XChaCha20Poly1305::new_from_slice(&derived).expect("a 32-byte key")
}

fn associated(version: u8, context: &str) -> Vec<u8> {
    [&[version], context.as_bytes()].concat()
}

pub fn seal(key: &[u8; 32], context: &str, plain: &[u8]) -> Vec<u8> {
    seal_with(key, context, plain, crate::random())
}

fn seal_with(key: &[u8; 32], context: &str, plain: &[u8], nonce: [u8; NONCE]) -> Vec<u8> {
    let sealed = cipher(key)
        .encrypt(
            &XNonce::from(nonce),
            Payload {
                msg: plain,
                aad: &associated(VERSION, context),
            },
        )
        .expect("a backup fits");
    [&[VERSION], nonce.as_slice(), &sealed].concat()
}

pub fn open(key: &[u8; 32], context: &str, sealed: &[u8]) -> Result<Vec<u8>, Unopened> {
    let (version, rest) = sealed.split_first().ok_or(Unopened::WontOpen)?;
    if *version != VERSION {
        return Err(Unopened::Version(*version));
    }
    if rest.len() < NONCE {
        return Err(Unopened::WontOpen);
    }
    let (nonce, body) = rest.split_at(NONCE);
    let nonce: [u8; NONCE] = nonce.try_into().map_err(|_| Unopened::WontOpen)?;
    cipher(key)
        .decrypt(
            &XNonce::from(nonce),
            Payload {
                msg: body,
                aad: &associated(*version, context),
            },
        )
        .map_err(|_| Unopened::WontOpen)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> [u8; 32] {
        std::array::from_fn(|index| index as u8)
    }

    #[test]
    fn a_key_reads_as_it_is_written() {
        // bytes 00..1f, then the first two bytes of
        // SHA-256("sealbox/recovery-key/v1" || key): worked out apart from
        // this code, with Python's hashlib
        let written = format(&key());
        assert_eq!(written, VECTOR_KEY);
        assert_eq!(written.len(), 55 + 10);
        assert_eq!(parse(&written), Some(key()));
        for _ in 0..64 {
            let fresh = new_key();
            assert_eq!(parse(&format(&fresh)), Some(fresh));
        }
    }

    #[test]
    fn a_key_reads_however_it_is_typed() {
        let written = format(&key());
        let sloppy = written
            .to_lowercase()
            .replace('-', "  ")
            .replace('0', "o")
            .replace('1', "l");
        assert_eq!(parse(&sloppy), Some(key()));
        assert_eq!(parse(&format!(" {written}\n")), Some(key()));
    }

    #[test]
    fn a_typo_is_caught() {
        let written = format(&key());
        // every single character changed to every other: none passes
        let characters: Vec<char> = written.chars().collect();
        for (index, original) in characters.iter().enumerate() {
            if *original == '-' {
                continue;
            }
            for other in ALPHABET.iter().map(|each| *each as char) {
                if other == *original {
                    continue;
                }
                let mut typo = characters.clone();
                typo[index] = other;
                let typo: String = typo.into_iter().collect();
                // two check bytes: a changed character passes once in 65,536
                assert_ne!(parse(&typo), Some(key()), "{typo}");
            }
        }
        // two neighbours swapped
        let mut swapped = characters.clone();
        swapped.swap(3, 4);
        assert_eq!(parse(&swapped.into_iter().collect::<String>()), None);
        assert_eq!(parse(&written[..written.len() - 1]), None, "cut short");
        assert_eq!(parse(&format!("{written}0")), None, "too long");
        assert_eq!(
            parse(&written.replace('2', "U")),
            None,
            "not in the alphabet"
        );
        assert_eq!(parse(""), None);
    }

    #[test]
    fn a_backup_opens_with_its_key_and_context_only() {
        let sealed = seal(&key(), "whose|rev", b"keys");
        assert_eq!(open(&key(), "whose|rev", &sealed).unwrap(), b"keys");
        assert_eq!(
            open(&new_key(), "whose|rev", &sealed),
            Err(Unopened::WontOpen)
        );
        assert_eq!(
            open(&key(), "another|rev", &sealed),
            Err(Unopened::WontOpen)
        );
        assert_ne!(seal(&key(), "c", b"same"), seal(&key(), "c", b"same"));
    }

    #[test]
    fn a_backup_altered_or_cut_short_doesnt_open() {
        let sealed = seal(&key(), "c", b"keys");
        for index in 1..sealed.len() {
            let mut altered = sealed.clone();
            altered[index] ^= 1;
            assert_eq!(
                open(&key(), "c", &altered),
                Err(Unopened::WontOpen),
                "byte {index}"
            );
        }
        for length in 0..sealed.len() {
            let cut = &sealed[..length];
            assert_eq!(
                open(&key(), "c", cut),
                Err(Unopened::WontOpen),
                "{length} bytes"
            );
        }
    }

    #[test]
    fn a_later_version_is_said_not_guessed_at() {
        let mut sealed = seal(&key(), "c", b"keys");
        sealed[0] = 2;
        assert_eq!(open(&key(), "c", &sealed), Err(Unopened::Version(2)));
        // and a version byte can't be put back on another version's body:
        // it is part of what the cipher checks
        sealed[0] = VERSION;
        assert!(open(&key(), "c", &sealed).is_ok());
    }

    /// Pinned: a change to the labels, the derivation, the associated data
    /// or the layout shows here, and would lock every backup made before it.
    #[test]
    fn the_format_is_pinned() {
        let sealed = seal_with(&key(), "context", b"backup", [7u8; NONCE]);
        assert_eq!(hex::encode(&sealed), VECTOR_SEALED);
        assert_eq!(
            open(&key(), "context", &hex::decode(VECTOR_SEALED).unwrap()).unwrap(),
            b"backup"
        );
    }

    const VECTOR_KEY: &str = "000G4-0R40M-30E20-9185G-R38E1-W8124-GK2GA-HC5RR-34D1P-70X3R-FZJQR";
    const VECTOR_SEALED: &str = "010707070707070707070707070707070707070707070707071cd22ea8ce632e7869d142701ba24e49d95934de6e78";
}
