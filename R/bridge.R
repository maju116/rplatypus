# The bridge to the engine.
#
# Everything this package does eventually happens in Python. The point of this file is
# that a user never has to know that: no interpreter to choose, no environment to
# activate, no version to match. reticulate::py_require() declares what is needed and uv
# builds an isolated environment for it on first use.
#
# That isolation is the whole design. The R keras and tensorflow packages of 2020 shared
# one Python installation with whatever else the user had, so an unrelated change on the
# Python side could break an R session. Nothing here touches a Python anyone else uses.

#' The exact engine this version of platypus speaks to
#'
#' Pinned rather than ranged on purpose: pyplatypus is an alpha whose API still moves,
#' and an R package should not break because a Python dependency drifted underneath it.
#' @keywords internal
#' @noRd
pyplatypus_version <- "0.8.0a85"

#' The Python the engine needs, declared rather than left to whatever uv picks
#'
#' This is the engine's OWN floor - `requires-python` in `maju116/pyplatypus`'s manifest -
#' and `tests/testthat/test-python-floor.R` holds the two together, so a floor that moves
#' there turns this package red until it follows. The pin's ratchet, one field over.
#'
#' Until `rplatypus#338` nothing here said anything about the interpreter, and
#' `py_require()` takes a `python_version` it was never given. Measured on 2026-11-11:
#' reticulate filters uv's candidate list by these constraints and takes the FIRST that
#' satisfies them, so the declaration changes the answer in exactly one case - a machine
#' whose first candidate is below the floor - and that is the case worth fixing. On this
#' machine the list begins `3.11.11, 3.10.16, 3.12.9, 3.9.21, 3.13.2`, unsorted, and both
#' with and without the constraint the answer is 3.11.11: a no-op where it does not bite.
#'
#' What it buys where it does bite is the SHAPE of the failure. With no constraint, a
#' machine offering 3.10 first builds an environment uv then cannot resolve, and the user
#' reads that no version of `pyplatypus==<pin>` matches - on a route where they never chose
#' a Python at all. With it, reticulate stops first and names the constraint and the versions
#' it found, in R, before anything is downloaded. Measured both ways: `">=3.14"` and a
#' `">=3.99"` control each refuse here with that message.
#'
#' It is declared ONCE, in `.onLoad`. Asked for rather than assumed, on 2026-11-11: a
#' constraint survives `py_require(..., action = "remove")` and the add that follows it, so
#' [platypus_use_torch()] rebuilding the package list does not drop it.
#' @keywords internal
#' @noRd
pyplatypus_python <- ">=3.11"

#' What this session will ask for. Set by [platypus_use_torch()] before the engine starts.
#' @keywords internal
#' @noRd
.platypus_requirement <- local({
  extra <- NULL
  function(set) {
    if (!missing(set)) extra <<- set

    # Development escape hatch. The pin is deliberate - it stops an R release breaking
    # because the engine drifted underneath it - but it also means work on the two sides
    # cannot meet until the Python half is published. Pointing this at a source tree lets
    # them meet during development, and is never used by anyone installing the package.
    local_engine <- Sys.getenv("PLATYPUS_ENGINE_PATH", unset = "")
    if (nzchar(local_engine)) {
      # With the same extras as the published route, below. Without them the development
      # route is not the installed route: it was a bare path until writing the blood-cell
      # vignette, and that vignette could not be precomputed at all because
      # `weights = "bccd-yolo3"` found no huggingface_hub. A development escape hatch that
      # differs from the real path hides exactly the class of problem it should surface,
      # which is the same reason CI builds the vignettes rather than skipping them.
      return(sprintf("%s[%s]", normalizePath(local_engine, mustWork = TRUE),
                     paste(c(extra, c("hub", "encoders")), collapse = ",")))
    }

    # `hub` and `encoders` are always asked for, although both are optional in the Python
    # package. They are optional there because most runs never fetch published weights or
    # name a backbone, and an air-gapped install cannot do the first at all. From R the
    # environment is built by this package, and leaving either out means a documented
    # feature that cannot work for anybody.
    #
    # That was not hypothetical for `hub`: `weights = "dsbowl-unet"` was unusable from R in
    # every release that had it, and nothing in either test suite could see it, because the
    # pin's test surface is the package and never its extras. The only thing that found it
    # was writing the documentation as a user would run it.
    #
    # The cost is measured rather than assumed. `hub` adds huggingface_hub, 0.8 MB.
    # `encoders` adds timm and torchvision, 10.3 MB together - against torch's own 555 MB
    # wheel, and several gigabytes once its CUDA libraries arrive. Under 2% of torch alone,
    # which is not a trade worth making someone opt into.
    #
    # Nothing here reaches the network at import. Installing needs one connection; after
    # that the cache serves everything, and only fetching weights by name needs a network
    # again.
    always <- c("hub", "encoders")
    extras <- paste(c(extra, always), collapse = ",")
    sprintf("pyplatypus[%s]==%s", extras, pyplatypus_version)
  }
})

# Holds the imported module. Populated lazily, so loading this package costs nothing.
.platypus <- new.env(parent = emptyenv())

#' Complain about RETICULATE_PYTHON before it complains about us
#'
#' It overrides py_require() completely, so a stale value turns every function in this
#' package into an unreadable failure somewhere inside reticulate. This was not
#' hypothetical: the author's own machine carried a RETICULATE_PYTHON pointing at an
#' Anaconda deleted years earlier, and it broke the first run of the prototype.
#' @keywords internal
#' @noRd
check_reticulate_python <- function() {
  value <- Sys.getenv("RETICULATE_PYTHON", unset = NA_character_)
  if (is.na(value) || !nzchar(value)) {
    return(invisible(NULL))
  }
  if (!file.exists(value)) {
    packageStartupMessage(
      "platypus: RETICULATE_PYTHON points at '", value, "', which does not exist.\n",
      "  That setting overrides the isolated environment this package manages, so ",
      "nothing here will work\n  until it is removed. Look in ~/.Renviron and ~/.bashrc, ",
      "then restart R."
    )
  } else {
    packageStartupMessage(
      "platypus: RETICULATE_PYTHON is set to '", value, "'.\n",
      "  That Python will be used instead of the isolated environment this package ",
      "manages, so it must\n  have pyplatypus installed. Unset it to let platypus ",
      "handle this itself."
    )
  }
  invisible(NULL)
}

#' Explain a failure to start the engine
#'
#' Separated from the handler so it can be tested without breaking a Python installation.
#'
#' One case deserves its own paragraph. uv caches what an index told it, so for a while
#' after a new pyplatypus is published uv still believes the version this package pins
#' does not exist - and says so in a way that sounds permanent: "no version of
#' pyplatypus==x". Anyone who updates platypus the day a release goes out can meet it, and
#' nothing in the message hints that the fix is local and takes a second.
#' @keywords internal
#' @noRd
engine_start_failure <- function(message) {
  stale_index <- grepl("no version of pyplatypus", message, fixed = TRUE) ||
    grepl("No solution found when resolving", message, fixed = TRUE)

  out <- paste0(
    "platypus could not start its Python engine.\n",
    "  ", message, "\n\n"
  )
  if (stale_index) {
    paste0(
      out,
      "  ", .platypus_requirement(), " does exist. uv is answering from a cached copy of ",
      "the package\n  index, which happens for a while after a release.\n\n",
      "  Clear the index cache - not the whole cache, which would throw away the multi-",
      "gigabyte\n  PyTorch download along with it:\n\n",
      "    rm -rf \"$(uv cache dir)\"/simple-v*\n\n",
      "  `uv cache clean pyplatypus` is not enough: it removes that package's built ",
      "artifacts\n  and leaves the index response that says the version does not exist.\n"
    )
  } else {
    paste0(
      out,
      "  The first call needs to download ", .platypus_requirement(), " and PyTorch, ",
      "which needs a network\n  connection once. After that it is cached and works ",
      "offline. See `?platypus_status`.\n"
    )
  }
}

#' Which PyTorch build this session should ask for, before anything starts Python
#'
#' `py_require()` is session state, so the choice made by [platypus_use_torch()] does not
#' survive a restart - and on a card older than Turing, forgetting it costs about ten
#' times the training time without costing an error. This reads the choice from an option
#' or an environment variable so it can be made once, in `~/.Rprofile` or `~/.Renviron`.
#'
#' The option wins over the variable: a session can override what a machine was configured
#' with, and not the other way round. An unrecognised value is reported and ignored rather
#' than raising, because a bad line in a startup file must not make the package
#' unloadable.
#' @keywords internal
#' @noRd
torch_build_requested <- function() {
  value <- getOption("rplatypus.torch", default = NULL)
  if (is.null(value)) {
    value <- Sys.getenv("PLATYPUS_TORCH", unset = "")
  }
  if (!is.character(value) || length(value) != 1L || !nzchar(value)) {
    return(NULL)
  }
  if (!value %in% c("pascal", "default")) {
    packageStartupMessage(
      "platypus: ignoring a torch build called '", value, "'.\n",
      "  `rplatypus.torch` and PLATYPUS_TORCH take \"pascal\" - the last build against ",
      "CUDA 12, for a\n  GTX 10-series card or older - or \"default\"."
    )
    return(NULL)
  }
  if (identical(value, "default")) NULL else value
}

#' Say so when the engine that answered is not the one this release was built against
#'
#' The pin is the mechanism rather than caution: an R release cannot break because the
#' engine drifted underneath it. On the one route where that does not hold - a
#' `RETICULATE_PYTHON` pointing at somebody's own environment - nothing used to compare
#' the two, so a mismatch arrived as a validator refusing a configuration field by name,
#' which tells a reader nothing about their interpreter.
#'
#' A warning rather than a refusal: the only way to reach this state is to have gone out
#' of one's way, and refusing would also break somebody deliberately testing an engine
#' they built. The message names both versions, which is what makes it actionable.
#'
#' `PLATYPUS_ENGINE_PATH` is exempt: that route asks for a source tree with no version at
#' all, and is this package's own documented way of meeting an unpublished engine.
#'
#' **Called from `shim()` as well as from the delayed import's `on_load` hook, and the
#' first of those is the route that matters.** The hook fires when something touches the R
#' object `engine()` returns, and `engine()` is called once in this package - inside
#' `platypus_status()` - against 44 calls of `shim()`, whose own `import pyplatypus` never
#' touches that object. So for as long as the hook was the only site, a session that never
#' asked for the status compared nothing at all, and this warning described a route nobody
#' takes. `rplatypus#272`. Once per session, by a flag on the package environment.
#' @keywords internal
#' @noRd
check_engine_version <- function() {
  if (nzchar(Sys.getenv("PLATYPUS_ENGINE_PATH", unset = ""))) {
    return(invisible(NULL))
  }
  theirs <- tryCatch(.platypus$engine[["__version__"]], error = function(e) NULL)
  if (is.null(theirs) || identical(theirs, pyplatypus_version)) {
    return(invisible(NULL))
  }
  warning(
    "platypus: this package pins pyplatypus ", pyplatypus_version,
    " and the engine that answered is ", theirs, ".\n",
    "  The pin is what keeps an R release from breaking when the engine moves, and it is ",
    "not in force here.\n  A configuration this package sends may be refused by name, or ",
    "quietly mean something else.\n  RETICULATE_PYTHON is the usual cause; unset it to let ",
    "platypus manage the environment itself.",
    call. = FALSE
  )
  invisible(NULL)
}

#' The same comparison, at most once in a session
#'
#' Both call sites want it once: `shim()` is on the path of all 44 engine calls and
#' `.onLoad`'s hook fires on the first touch of the delayed import. The flag is set
#' **before** the comparison runs rather than after, because reading the engine's version
#' touches that delayed import, whose hook calls this again - so the flag is re-entry
#' protection first and an optimisation second.
#'
#' Separate from `check_engine_version()` on purpose: that function's contract is "compare
#' and warn", a test calls it twice to read both halves of the message, and folding a
#' once-per-session flag into it made the second call silent. A guard belongs at the site
#' that needs guarding.
#' @keywords internal
#' @noRd
check_engine_version_once <- function() {
  if (isTRUE(.platypus$version_checked)) {
    return(invisible(NULL))
  }
  .platypus$version_checked <- TRUE
  check_engine_version()
}

#' The OpenMP runtime this R already carries, if it carries one
#'
#' An R linked to an OpenMP BLAS cannot hold torch in the same process. reticulate runs
#' Python **inside** this process, the torch wheel for arm64 macOS ships
#' `torch/lib/libomp.dylib` of its own, and the OpenMP runtime ends the program when it
#' meets a second copy - `OMP: Error #15`, then `Abort trap: 6`, measured on an Apple M3
#' Pro with R from Homebrew on 2026-12-02.
#'
#' **It follows the dependency chain rather than matching a name - though not for the
#' reason this comment first gave.** The first version argued that a grep for `omp` over
#' R's BLAS cannot match, because the chain is `libRblas -> libopenblas -> libomp` and
#' `openblas` does not carry those letters. A report from an M3 Pro on 2026-12-08 refutes
#' it: `libomp.dylib` is a DIRECT dependency of that machine's BLAS, so such a grep would
#' have matched. What the field reading vindicates instead is asking about LINKAGE rather
#' than about a name, and it does so from both sides at once - the library there is called
#' `libopenblasp`, where `p` is OpenBLAS's pthreads suffix, and it links `libomp` anyway.
#' So a name is wrong in both directions: it misses an `openblas` that carries the runtime,
#' and it clears a `libopenblasp` that is not clean.
#'
#' `extSoftVersion()` rather than `sessionInfo()`: measured equal on the BLAS path and
#' cheaper, because it does not walk the loaded packages.
#'
#' @param libraries Paths to ask about. R's own BLAS and LAPACK by default, through
#'   `math_libraries()` rather than through an expression written here - see that function
#'   for why a default argument is a thing nothing tests.
#' @param otool The tool that reads a Mach-O's dependencies. Absent on a machine with no
#'   command line tools, which is answered with NULL rather than an error.
#' @return The path of the OpenMP runtime found, or NULL.
#' @keywords internal
#' @noRd
#' R's own BLAS and LAPACK, as paths
#'
#' Its own function rather than an expression in `openmp_runtime_behind()`'s signature, so
#' that something can test it. As a default argument it was exercised by NOTHING - every
#' test of that function supplies `libraries`, so the expression never ran - and it was
#' wrong for the whole of its short life: `extSoftVersion()` carries eleven names and
#' `LAPACK` is not one of them, so `extSoftVersion()[c("BLAS", "LAPACK")]` answered the
#' BLAS path and an `NA`, which the caller then filtered away. The LAPACK half never
#' existed in production while a test named after it passed, because that test passes the
#' paths in. Found on 2026-12-08 by calibrating the function against a field report.
#'
#' `La_library()` is where R keeps that answer. Single-bracket indexing on
#' `extSoftVersion()` rather than `[[`, because a missing name is then an `NA` to filter
#' instead of an error - which is exactly what kept this quiet, and is still the behaviour
#' worth having on a build that reports neither.
#'
#' @return Zero to two paths, deduplicated, with anything missing or empty dropped. A
#'   build whose BLAS and LAPACK are one library answers once rather than twice.
#' @keywords internal
#' @noRd
math_libraries <- function() {
  paths <- c(
    unname(extSoftVersion()["BLAS"]),
    tryCatch(La_library(), error = function(e) NA_character_)
  )
  unique(paths[!is.na(paths) & nzchar(paths)])
}

openmp_runtime_behind <- function(libraries = math_libraries(),
                                  otool = Sys.which("otool")) {
  # An early return rather than a guard, which is worth the distinction because it was
  # measured: delete it and every test here still passes, since the `tryCatch` below
  # reaches the same NULL. What it saves is a shell spawned for each library on a machine
  # with no command line tools, where `Sys.which()` answers "".
  if (!length(otool) || !nzchar(otool)) {
    return(NULL)
  }
  dependencies <- function(path) {
    if (!nzchar(path) || !file.exists(path)) {
      return(character())
    }
    out <- tryCatch(
      suppressWarnings(system2(otool, c("-L", path), stdout = TRUE, stderr = FALSE)),
      error = function(e) character()
    )
    if (length(out) < 2L) {
      return(character())
    }
    # The first line is the file's own name; every other is a dependency followed by its
    # compatibility versions in brackets.
    trimws(sub("[[:space:]]*\\(.*$", "", out[-1L]))
  }
  libraries <- libraries[!is.na(libraries) & nzchar(libraries)]
  for (library in libraries) {
    direct <- dependencies(library)
    found <- grep("libomp", direct, value = TRUE, fixed = FALSE)
    if (length(found)) {
      return(found[[1L]])
    }
    # One hop out: a BLAS usually names its own implementation, and the OpenMP runtime
    # hangs off that rather than off the library R was built against.
    for (middle in grep("blas|lapack", direct, value = TRUE, ignore.case = TRUE)) {
      found <- grep("libomp", dependencies(middle), value = TRUE)
      if (length(found)) {
        return(found[[1L]])
      }
    }
  }
  NULL
}

#' Say so before the engine loads torch, rather than letting the process end
#'
#' A warning and not a refusal: a refusal cannot be overridden by somebody holding a
#' working combination this did not recognise, and the cost of being wrong is then a
#' session that cannot run at all. Decided 2026-12-04.
#' @keywords internal
#' @noRd
check_openmp_clash <- function(sysname = Sys.info()[["sysname"]], ...) {
  if (!identical(sysname, "Darwin")) {
    return(invisible(NULL))
  }
  runtime <- openmp_runtime_behind(...)
  if (is.null(runtime)) {
    return(invisible(NULL))
  }
  warning(
    "platypus: this R already carries an OpenMP runtime - ", runtime, ".\n",
    "  torch brings its own, and reticulate runs Python inside this very process, so the ",
    "two meet.\n  The OpenMP runtime ends a program when that happens, with ",
    "`OMP: Error #15` and no condition R can catch.\n",
    "  An R whose BLAS carries no OpenMP - the build from CRAN, rather than one from a ",
    "package manager - does not have this.\n  The runtime names ",
    "KMP_DUPLICATE_LIB_OK=TRUE itself, and calls it unsafe in the same sentence: it may ",
    "crash or silently produce wrong numbers.",
    call. = FALSE
  )
  invisible(NULL)
}

#' The same check, at most once in a session
#'
#' `shim()`'s reason, one guard over: it is on the path of every engine call, and this one
#' has to run BEFORE the import that loads torch rather than after it.
#' @keywords internal
#' @noRd
check_openmp_clash_once <- function() {
  if (isTRUE(.platypus$openmp_checked)) {
    return(invisible(NULL))
  }
  .platypus$openmp_checked <- TRUE
  check_openmp_clash()
}

.onLoad <- function(libname, pkgname) {
  check_reticulate_python()
  # Before `py_require()`, because the requirement is built from it and nothing after this
  # point can change what the environment will be without a restart.
  requested <- torch_build_requested()
  if (!is.null(requested)) .platypus_requirement(requested)
  # `python_version` as well as the packages: without it the interpreter is whatever uv's
  # candidate list happens to offer first, which on a machine with an old Python is a
  # resolver failure about the engine's version rather than a readable word about Python.
  reticulate::py_require(.platypus_requirement(), python_version = pyplatypus_python)

  .platypus$engine <- reticulate::import(
    "pyplatypus",
    delay_load = list(
      # Nothing is downloaded until a function actually needs Python, so library(rplatypus)
      # stays instant and works offline.
      # Fires when something first needs Python, which is the earliest moment the
      # engine's own version can be asked for.
      on_load = function() {
        check_engine_version_once()
      },
      on_error = function(e) {
        stop(engine_start_failure(conditionMessage(e)), call. = FALSE)
      }
    )
  )
  invisible(NULL)
}

#' The Python engine, imported on first use
#' @keywords internal
#' @noRd
engine <- function() {
  .platypus$engine
}

#' The R-facing shim
#'
#' A small Python module shipped with this package. It exists because exceptions do not
#' survive the crossing usefully - reticulate hands R the message and drops the object -
#' so everything it does returns data instead of raising. See inst/python.
#' @keywords internal
#' @noRd
shim <- function() {
  if (is.null(.platypus$shim)) {
    # BEFORE the import rather than after it: that import is `import pyplatypus`, which
    # loads torch, which is the moment the second OpenMP runtime arrives. A warning after
    # it would be printed by a process that has already ended.
    check_openmp_clash_once()
    .platypus$shim <- reticulate::import_from_path(
      "platypus_shim",
      path = system.file("python", package = "rplatypus", mustWork = TRUE)
    )
    # The version comparison runs HERE as well as on the delayed import's own `on_load`
    # hook, and this is the route that matters. That hook fires only when something touches
    # the R object `engine()` returns, and `engine()` is called once in this whole package,
    # inside `platypus_status()`; every other engine call - 44 of them - comes through this
    # shim, whose own `import pyplatypus` never touches the delayed object. So a session
    # that never asked for the status never compared anything, which left `rplatypus#214`'s
    # warning describing a route nobody takes. `rplatypus#272`.
    check_engine_version_once()
  }
  .platypus$shim
}

#' Is the engine ready?
#'
#' Reports whether the Python side has been started, and what it is. Calling this does
#' not start it - use it to check before a long run, or when something is wrong.
#'
#' @section Updating this package:
#'
#' **Nothing to do.** Each release of this package pins one exact engine version, that
#' pin is what gets declared when the package loads, and the environment is resolved from
#' it on first use. Install a newer `rplatypus` and the next session uses the engine it
#' asks for; the first call after the upgrade fetches the new engine - a few hundred
#' kilobytes, with PyTorch already cached - and the environment the old version used is
#' left alone, so going back to it costs nothing either.
#'
#' That is the opposite of the arrangement most R packages wrapping Python have, where a
#' persistent environment is installed once by hand and updating the R package does not
#' touch it. Here there is no environment anybody maintains: there is a pin, and the
#' environment always matches it. The cost is that the two cannot be moved separately -
#' which is the point, since a release that could drift from its engine is the failure
#' the pin exists to prevent.
#'
#' One case is worth knowing: updating **on the day the engine is published**, uv may
#' still be serving a cached index listing and report that the pinned version does not
#' exist. It is a stale read rather than a missing release, it mends itself, and the
#' failure message says so.
#'
#' If `RETICULATE_PYTHON` is set, none of this applies - that Python is used whatever the
#' pin says, and a mismatch is reported as a warning naming both versions.
#'
#' @return A list with the engine version, the interpreter in use and where its
#'   environment lives, or `NULL` fields when Python has not been started yet.
#'
#' @section Why this page shows no output:
#' What this prints is a property of the machine it runs on, so an example output here
#' would describe whichever machine built this page rather than yours. Run it and read
#' your own.
#'
#' @export
#' @examples
#' \dontrun{
#' platypus_status()
#' }
platypus_status <- function() {
  started <- reticulate::py_available(initialize = FALSE)
  out <- list(
    requirement = .platypus_requirement(),
    started = started,
    reticulate = as.character(utils::packageVersion("reticulate")),
    reticulate_python = Sys.getenv("RETICULATE_PYTHON", unset = NA_character_)
  )
  if (started) {
    config <- reticulate::py_config()
    out$python <- config$python
    out$python_version <- as.character(config$version)
    out$environment <- config$virtualenv
    out$engine_version <- tryCatch(engine()$`__version__`, error = function(e) NA_character_)
  }
  structure(out, class = "platypus_status")
}

#' @export
print.platypus_status <- function(x, ...) {
  cat("platypus engine\n")
  cat("  requires    :", x$requirement, "\n")
  cat("  started     :", if (isTRUE(x$started)) "yes" else "no (starts on first use)", "\n")
  if (isTRUE(x$started)) {
    cat("  version     :", x$engine_version, "\n")
    cat("  python      :", x$python, paste0("(", x$python_version, ")"), "\n")
    cat("  environment :", x$environment, "\n")
  }
  if (!is.na(x$reticulate_python)) {
    cat("  note        : RETICULATE_PYTHON is set, overriding the managed environment\n")
  }
  invisible(x)
}


#' Ask for a particular PyTorch build
#'
#' Call this before anything starts the engine - straight after `library(rplatypus)` - and
#' before the first call that needs Python.
#'
#' There is one reason to: **a GeForce GTX 10-series card, or anything older**. PyTorch
#' 2.8 and later ship CUDA 13 builds, and CUDA 13 dropped the Maxwell, Pascal and Volta
#' generations outright. No driver update brings them back. Without this, such a card is
#' simply not used and everything runs on the processor, perhaps ten times slower, with
#' nothing obviously wrong.
#'
#' On anything from Turing - the RTX 20-series onwards - the default is correct and this
#' is unnecessary.
#'
#' @section Saying it once instead of every session:
#'
#' `py_require()` is session state, so this does not survive a restart - and forgetting it
#' costs about ten times the training time without costing an error, which is the kind of
#' bill that goes unnoticed. Set it where a session starts instead:
#'
#' ```r
#' options(rplatypus.torch = "pascal")   # ~/.Rprofile
#' ```
#'
#' or `PLATYPUS_TORCH=pascal` in `~/.Renviron`, which also reaches runs that never load an
#' `.Rprofile` - `Rscript`, a scheduler, CI. The option wins over the variable, so a
#' session can override what a machine was configured with. `"default"` asks for the
#' ordinary build, which is how to turn the setting off for one session without editing
#' the file it came from.
#'
#' Both are read when the package is loaded, which is the last moment anything can change
#' what the environment will be. A value neither of them recognises is reported at load
#' and ignored: a bad line in a startup file should not make the package unloadable.
#'
#' @param build `"pascal"` for the last PyTorch built against CUDA 12, or `NULL` for the
#'   default.
#' @return The requirement string now in force, invisibly.
#'
#' @section Why this page shows no output:
#' What this prints is a property of the machine it runs on, so an example output here
#' would describe whichever machine built this page rather than yours. Run it and read
#' your own.
#'
#' @export
#' @examples
#' \dontrun{
#' library(rplatypus)
#' platypus_use_torch("pascal")   # GTX 10-series and older
#' }
platypus_use_torch <- function(build = c("pascal", "default")) {
  build <- if (is.null(build)) "default" else match.arg(build)
  if (reticulate::py_available(initialize = FALSE)) {
    stop(
      "The engine has already started, so the PyTorch build can no longer be changed.\n",
      "  Call platypus_use_torch() right after library(rplatypus), before anything that ",
      "needs Python.\n  Restart R to change it now.",
      call. = FALSE
    )
  }
  # `py_require()` accumulates by default, and .onLoad has already declared the plain
  # requirement. Asking again left *both* strings in the list, and uv refused the pair
  # because the two resolve to different torch builds - so this function could never do
  # the one thing it exists for, on exactly the machines it exists for. The previous
  # string is withdrawn before the new one is declared; `action = "set"` would do it in
  # one call and would also drop reticulate's own numpy.
  reticulate::py_require(.platypus_requirement(), action = "remove")
  .platypus_requirement(if (identical(build, "default")) NULL else build)
  reticulate::py_require(.platypus_requirement())
  invisible(.platypus_requirement())
}

#' Where the work will happen
#'
#' Reports the PyTorch build in use and the device it can see. Starts the engine if it is
#' not running.
#'
#' The answer comes from the engine's own `device_report()` since `0.8.0a38` - this
#' package used to compute it, in a file of Python it ships, where no user of the engine
#' could reach it. What stays here is the advice: the line telling you to call
#' [platypus_use_torch()] is about R's session model and would mean nothing to somebody
#' who installed the engine with pip.
#'
#' **An accelerator that is not CUDA is named**, because the published weights were all
#' trained on CUDA cards and a score from another backend is not directly comparable with
#' the registry's. Until `0.8.0a38` the engine asked about CUDA alone, so an Apple Silicon
#' Mac reported `cpu` while a working `mps` backend sat in the same installation.
#'
#' @return A list, printed readably.
#'
#' @section Why this page shows no output:
#' What this prints is a property of the machine it runs on, so an example output here
#' would describe whichever machine built this page rather than yours. Run it and read
#' your own.
#'
#' @export
#' @examples
#' \dontrun{
#' platypus_device()
#' }
platypus_device <- function() {
  structure(shim()$device_report(), class = "platypus_device")
}

#' @export
print.platypus_device <- function(x, ...) {
  cat("torch      :", x$torch, "\n")
  cat("cuda build :", x$cuda_build, "\n")
  cat("device     :", x$device, "\n")
  # Only when it is not CUDA. Every published set of weights was trained on a CUDA card,
  # so that is the unremarkable case and naming it would be noise in the line above; an
  # `mps` or `xpu` run is the one worth saying out loud, because a number from it is not
  # obviously comparable with the registry's.
  if (!is.null(x$backend) && !identical(x$backend, "cuda")) {
    cat("backend    :", x$backend, "- not CUDA, so scores are not directly\n")
    cat("             comparable with the published weights, which were trained on it\n")
  }
  if (isTRUE(x$gpu_present_but_unusable)) {
    cat("\n  This machine has a GPU that this PyTorch build cannot use, so the work will\n")
    cat("  run on the processor instead - often about ten times slower.\n")
    cat("  For a GTX 10-series card or older, restart R and call:\n")
    cat("      platypus_use_torch(\"pascal\")\n")
  }
  invisible(x)
}
