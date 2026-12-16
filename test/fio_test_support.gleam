import fio

/// Absolute path of `name` in a scratch directory under `build/`, so tests
/// never write into the project root.
pub fn tmp(name: String) -> String {
  let assert Ok(cwd) = fio.current_directory()
  let root = fio.join(cwd, "build/fio_test_tmp")
  let assert Ok(_) = fio.create_directory_all(root)
  fio.join(root, name)
}
