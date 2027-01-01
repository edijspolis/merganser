//! The order that files are listed in.

/// What to sort a path by: folder by folder, without regard to capital letters, and with numbers by how large they are,
/// so that `f800` comes before `f10400`. Files of a folder always stay together.
pub fn by_path(path: &str) -> Vec<u8> {
    let mut key = Vec::with_capacity(path.len() * 2 + 8);
    for name in path.split('/') {
        let low = name.to_lowercase();
        let mut rest = low.as_bytes();
        while let Some(first) = rest.first() {
            let digits = rest.iter().take_while(|b| b.is_ascii_digit()).count();
            if digits == 0 {
                key.push(*first);
                rest = &rest[1..];
                continue;
            }
            let (number, after) = rest.split_at(digits);
            let number = &number[number.iter().take_while(|b| **b == b'0').count()..];
            // a longer number is larger, and all of them stand where digits do among the letters
            key.extend([b'0', number.len().min(255) as u8]);
            key.extend(number);
            rest = after;
        }
        // names that only differ in capital letters or zeros are still two, and nothing is smaller than the end of one
        key.push(0);
        key.extend(name.as_bytes());
        key.push(0);
    }
    key
}

#[cfg(test)]
mod tests {
    use super::by_path;

    #[test]
    fn numbers_count_and_folders_stay_together() {
        let right = [
            "1.txt", "02.txt", "2.txt", "10.txt", "a", "a/f", "a/f0", "a/f00", "a/f1", "a/f800.js", "a/f0801.js", "a/f10400.js", "a/f10400b.js", "a/F10401.js", "a-b", "a.txt", "p2/z", "p10/a", "README.md", "Src/a",
            "Src/c", "src/a", "src/b", "v1.2.9", "v1.2.10", "v1.10.0", "ž9", "ž10",
        ];
        let mut all: Vec<&str> = right.iter().rev().copied().collect();
        all.sort_by_cached_key(|p| by_path(p));
        assert_eq!(all, right);
        let long = format!("{}1", "9".repeat(300));
        assert!(by_path(&long) > by_path("9"));
    }
}
