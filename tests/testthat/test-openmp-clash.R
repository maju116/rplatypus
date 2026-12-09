# An R linked to an OpenMP BLAS cannot hold torch in the same process, and the package says
# so before the import that would end the session. Nothing here needs the engine, Python or
# a network: the whole question is which libraries a Mach-O names, so `otool` is stubbed and
# the fixture is empty files. Windows has no such tool and no such problem.

skip_on_os("windows")

# A chain in the shape a Homebrew R has: the library R names is NOT the one carrying
# OpenMP, and its own name contains neither "openblas" nor "omp". That is the case a check
# written as a name match gets wrong, so it is the first one here.
fixture <- function(env = parent.frame()) {
  root <- withr::local_tempdir(.local_envir = env)
  lib <- function(name) {
    path <- file.path(root, name)
    file.create(path)
    path
  }
  paths <- list(
    blas       = lib("libRblas.dylib"),
    openblas   = lib("libopenblas.0.dylib"),
    omp        = lib("libomp.dylib"),
    pthread    = lib("libopenblas_pthread.dylib"),
    clean_blas = lib("libRblas_clean.dylib"),
    lapack     = lib("libRlapack.dylib")
  )

  # The stub answers the way otool does: the file's own name, then one dependency a line,
  # tab-indented, each followed by its compatibility versions in brackets.
  otool <- file.path(root, "otool")
  writeLines(c(
    "#!/bin/sh",
    'f="$2"',
    'printf "%s:\\n" "$f"',
    'case "$f" in',
    paste0('  *libRblas.dylib)        printf "\\t%s (compatibility version 0.0.0)\\n" "',
           paths$openblas, '" ;;'),
    paste0('  *libRblas_clean.dylib)  printf "\\t%s (compatibility version 0.0.0)\\n" "',
           paths$pthread, '" ;;'),
    paste0('  *libopenblas.0.dylib)   printf "\\t%s (compatibility version 5.0.0)\\n" "',
           paths$omp, '" ;;'),
    paste0("  *libopenblas_pthread.dylib) printf",
           ' "\\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\\n" ;;'),
    paste0('  *libRlapack.dylib)      printf "\\t%s (compatibility version 5.0.0)\\n" "',
           paths$omp, '" ;;'),
    '  *) printf "\\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\\n" ;;',
    "esac"
  ), otool)
  Sys.chmod(otool, "0755")
  c(paths, list(otool = otool, root = root))
}

test_that("it follows the chain to a runtime the library's own name does not mention", {
  f <- fixture()
  # The decisive case: `libRblas.dylib` carries OpenMP through `libopenblas`, and neither
  # the path R reports nor the word `openblas` contains the letters `omp`.
  expect_identical(
    rplatypus:::openmp_runtime_behind(libraries = f$blas, otool = f$otool),
    f$omp
  )
  expect_false(grepl("omp", basename(f$blas), ignore.case = TRUE))
  expect_false(grepl("omp", "libopenblas.0.dylib", ignore.case = TRUE))
})

test_that("a runtime named directly is found without the hop", {
  f <- fixture()
  expect_identical(
    rplatypus:::openmp_runtime_behind(libraries = f$openblas, otool = f$otool),
    f$omp
  )
})

test_that("LAPACK is asked as well as BLAS", {
  f <- fixture()
  expect_identical(
    rplatypus:::openmp_runtime_behind(libraries = c(f$clean_blas, f$lapack), otool = f$otool),
    f$omp
  )
})

test_that("a BLAS that carries no OpenMP is left alone", {
  f <- fixture()
  # The specificity control, and the reason this follows dependencies rather than names:
  # an OpenBLAS threaded with pthreads pulls no libomp, and a check keyed on the word
  # `openblas` would condemn it.
  expect_null(rplatypus:::openmp_runtime_behind(libraries = f$clean_blas, otool = f$otool))
})

test_that("it answers NULL rather than failing when it cannot look", {
  f <- fixture()
  expect_null(rplatypus:::openmp_runtime_behind(libraries = f$blas, otool = ""))
  # Length zero as well as empty. This is a contract rather than a catch: measured, the
  # early return above it can be deleted and every case here still passes, because the
  # tryCatch around the call answers the same NULL by a longer road.
  expect_null(rplatypus:::openmp_runtime_behind(libraries = f$blas, otool = character()))
  expect_null(rplatypus:::openmp_runtime_behind(libraries = character(), otool = f$otool))
  expect_null(
    rplatypus:::openmp_runtime_behind(
      libraries = file.path(f$root, "not-here.dylib"),
      otool = f$otool
    )
  )
})

test_that("the warning fires on macOS, names the runtime, and is a warning", {
  f <- fixture()
  expect_warning(
    rplatypus:::check_openmp_clash(sysname = "Darwin", libraries = f$blas, otool = f$otool),
    "already carries an OpenMP runtime",
    fixed = TRUE
  )
  caught <- tryCatch(
    rplatypus:::check_openmp_clash(sysname = "Darwin", libraries = f$blas, otool = f$otool),
    warning = function(w) conditionMessage(w)
  )
  expect_match(caught, f$omp, fixed = TRUE)
  expect_match(caught, "OMP: Error #15", fixed = TRUE)
  # It names the way out and marks the unsafe one as unsafe, rather than recommending it.
  expect_match(caught, "CRAN", fixed = TRUE)
  expect_match(caught, "unsafe", fixed = TRUE)
})

test_that("nothing is said off macOS, or when no runtime is behind the BLAS", {
  f <- fixture()
  # The same inputs that warn above: only the platform differs, so this is the gate and
  # not a second way of finding nothing.
  expect_silent(
    rplatypus:::check_openmp_clash(sysname = "Linux", libraries = f$blas, otool = f$otool)
  )
  expect_silent(
    rplatypus:::check_openmp_clash(sysname = "Darwin", libraries = f$clean_blas, otool = f$otool)
  )
})

test_that("shim() asks before the import that loads torch, not after it", {
  # The functions above can be right and reached by nothing, and the ORDER is the whole
  # point: `import_from_path` runs `import pyplatypus`, which loads torch, which is the
  # moment the second OpenMP runtime arrives. A warning printed after it would be printed
  # by a process that has already ended. Asked of the deparsed body, which is what an
  # installed package has - the same instrument `.onLoad`'s own receipt uses.
  body_lines <- deparse(body(rplatypus:::shim))
  checked <- grep("check_openmp_clash_once", body_lines)
  imported <- grep("import_from_path", body_lines)
  expect_length(checked, 1L)
  expect_gte(length(imported), 1L)
  expect_lt(checked[[1L]], imported[[1L]])
})

test_that("math_libraries() carries BOTH of R's own, not only the BLAS", {
  # This is the default argument of the function above, and as an expression in a signature
  # it was exercised by NOTHING: every other test in this file passes `libraries` in. It was
  # also wrong - `extSoftVersion()` carries eleven names and `LAPACK` is not one of them, so
  # `extSoftVersion()[c("BLAS", "LAPACK")]` answered the BLAS path and an `NA` which the
  # caller filtered away in silence. The LAPACK half never ran in production while this
  # file's own "LAPACK is asked as well as BLAS" test passed, because that test supplies the
  # paths. Found on 2026-12-08 by calibrating against a field report.
  #
  # There are four assertions here and there were seven. `anyNA`, `all(nzchar())`,
  # `length >= 1` and `unique` were dropped for being unable to fail: the helper filters and
  # deduplicates, so every one of them was true by construction. A mutation named "put the
  # old expression back" passed because of exactly that, which is how they were caught.
  libs <- rplatypus:::math_libraries()

  blas <- unname(extSoftVersion()["BLAS"])
  la <- tryCatch(La_library(), error = function(e) NA_character_)

  # Asserted rather than made conditional: an R reporting neither is a finding worth a red
  # test rather than a case to skip quietly past.
  expect_false(is.na(blas))
  expect_false(is.na(la))

  # The two that bind. Dropping either source from the helper fails exactly one of them, and
  # the LAPACK line is the defect's own case.
  expect_true(blas %in% libs)
  expect_true(la %in% libs)
})

test_that("openmp_runtime_behind() takes its default FROM that function", {
  # A correct helper wired to nothing is the same defect one layer up, which is why this is
  # asked of the formals rather than by calling anything: every other test here supplies its
  # own paths, so none of them can see what the signature says.
  expect_identical(
    formals(rplatypus:::openmp_runtime_behind)$libraries,
    quote(math_libraries())
  )
})
