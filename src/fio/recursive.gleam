import fio/error.{type FioError, Enoent, Enotdir}
import fio/internal/io
import fio/path.{join}
import fio/types.{type FileInfo}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}

// Build a stable visited-set key from a FileInfo.
// On Windows stat returns inode 0 for all files; fall back to the full path
// string so we still detect cycles without relying on inode numbers.
fn inode_key(info: FileInfo, fallback_path: String) -> String {
  case info.inode {
    0 -> fallback_path
    _ ->
      "dev:" <> int.to_string(info.dev) <> ";ino:" <> int.to_string(info.inode)
  }
}

/// Recursively list files and directories (paths relative to `path`).
///
/// Uses a flat string accumulator for O(n) traversal.
///
/// **Symlink loop safety**: before descending into any directory, its real
/// `(dev, inode)` pair (obtained via `stat`, which follows symlinks) is
/// checked against the `visited` set. If already seen, the entry is listed
/// but not descended into, breaking any A->B->A or deeper circular chains.
pub fn list_recursive(path: String) -> Result(List(String), FioError) {
  use is_dir <- result.try(io.is_directory(path))
  case is_dir {
    True -> {
      use root_info <- result.try(io.file_info(path))
      let visited = set.from_list([inode_key(root_info, path)])
      use acc <- result.try(do_list_recursive(path, "", visited, []))
      Ok(list.reverse(acc))
    }
    False -> Error(Enotdir)
  }
}

// `visited`     - set of inode keys already entered, prevents loops.
// `current_rel` - relative path of the directory being scanned.
// `acc`         - reverse accumulator; reversed once at the call site.
fn do_list_recursive(
  root: String,
  current_rel: String,
  visited: Set(String),
  acc: List(String),
) -> Result(List(String), FioError) {
  let current_dir = case current_rel {
    "" -> root
    rel -> join(root, rel)
  }

  use items <- result.try(io.list_directory(current_dir))

  list.try_fold(items, acc, fn(inner_acc, item) {
    let item_rel = case current_rel {
      "" -> item
      rel -> join(rel, item)
    }
    let full_path = join(root, item_rel)

    use dir <- result.try(directory_info(full_path))

    case dir {
      None -> Ok([item_rel, ..inner_acc])
      Some(info) -> {
        let key = inode_key(info, full_path)
        case set.contains(visited, key) {
          // Already visited: list the entry but do not descend.
          True -> Ok([item_rel, ..inner_acc])
          False ->
            do_list_recursive(root, item_rel, set.insert(visited, key), [
              item_rel,
              ..inner_acc
            ])
        }
      }
    }
  })
}

/// Recursively copy `src` directory into `dest` (creates parents).
///
/// **Symlink loop safety**: directory symlinks whose resolved inode has
/// already been visited are skipped silently rather than followed forever.
/// A symlink whose target is missing is recreated as a symlink in `dest`.
pub fn copy_directory(src: String, dest: String) -> Result(Nil, FioError) {
  use is_dir <- result.try(io.is_directory(src))
  case is_dir {
    False -> Error(Enotdir)
    True -> {
      use root_info <- result.try(io.file_info(src))
      // `dest` counts as visited, so a `dest` inside `src` is not copied into itself.
      use _ <- result.try(io.create_directory_all(dest))
      use dest_info <- result.try(io.file_info(dest))
      let visited =
        set.from_list([inode_key(root_info, src), inode_key(dest_info, dest)])
      do_copy_directory(src, dest, visited)
    }
  }
}

fn do_copy_directory(
  src: String,
  dest: String,
  visited: Set(String),
) -> Result(Nil, FioError) {
  use _ <- result.try(io.create_directory_all(dest))
  use items <- result.try(io.list_directory(src))

  list.try_each(items, fn(item) {
    let src_path = join(src, item)
    let dest_path = join(dest, item)

    use dir <- result.try(directory_info(src_path))
    case dir {
      None -> copy_file_or_link(src_path, dest_path)
      Some(info) -> {
        let key = inode_key(info, src_path)
        case set.contains(visited, key) {
          True -> Ok(Nil)
          False ->
            do_copy_directory(src_path, dest_path, set.insert(visited, key))
        }
      }
    }
  })
}

// Metadata of `path` if it is a directory, following symlinks. `None` for
// anything else, including a symlink whose target is missing.
fn directory_info(path: String) -> Result(Option(FileInfo), FioError) {
  case io.file_info(path) {
    Ok(info) ->
      case types.file_info_type(info) {
        types.Directory -> Ok(Some(info))
        _ -> Ok(None)
      }
    Error(Enoent) ->
      case io.is_symlink(path) {
        Ok(True) -> Ok(None)
        _ -> Error(Enoent)
      }
    Error(e) -> Error(e)
  }
}

// Copies a file; a symlink whose target is missing is recreated as is.
fn copy_file_or_link(src: String, dest: String) -> Result(Nil, FioError) {
  case io.copy_file(src, dest) {
    Error(Enoent) ->
      case io.read_link(src) {
        Ok(target) -> io.create_symlink(target:, link: dest)
        Error(_) -> Error(Enoent)
      }
    other -> other
  }
}
