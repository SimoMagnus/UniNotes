# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(university_notes LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "uninotes")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# Librerie di Visual C++ (msvcp140, vcruntime140…) accanto all'eseguibile:
# chi installa l'app non deve installare a parte il Visual C++ Redistributable.
set(CMAKE_INSTALL_SYSTEM_RUNTIME_DESTINATION "${INSTALL_BUNDLE_LIB_DIR}")
set(CMAKE_INSTALL_SYSTEM_RUNTIME_COMPONENT Runtime)
set(CMAKE_INSTALL_UCRT_LIBRARIES FALSE)
include(InstallRequiredSystemLibraries)

# Testo dal vivo: su Windows lo fa Nemotron (NVIDIA Nemotron 3.5 ASR
# Streaming 0.6B, OpenMDW-1.1, nella conversione ONNX int8 di sherpa-onnx;
# le DLL arrivano con il plugin sherpa_onnx_windows). Il modello è INCLUSO
# nell'app: l'archivio ufficiale (tar.bz2 delle release asr-models di
# sherpa-onnx, 475 MB) si scarica una volta nella cache app/build/nemotron/
# (fuori dal repository; la CI la conserva con actions/cache e la può
# riempire prima con tool/prepara_modello_nemotron.py), se ne controlla lo
# SHA-256, se ne estraggono i quattro file (ognuno con il suo SHA-256) e si
# installano in data/nemotron/ accanto a uninotes.exe insieme ai testi delle
# licenze (OpenMDW-1.1, avviso con autore e provenienza, MIT, Apache-2.0): lo
# prendono UniNotes_setup.exe, lo zip e l'MSIX, che impacchettano la
# cartella Release. Se il download non riesce (build senza internet) la build
# continua e l'app scarica il modello da sola alla prima registrazione.
# -DUNINOTES_NEMOTRON=OFF per non includerlo. Il modello delle versioni fino
# al 07/11/2026 (data/parakeet/) non c'è più: una copia rimasta da una build
# precedente si toglie.
option(UNINOTES_NEMOTRON "Include il modello Nemotron nell'app" ON)
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/parakeet\")
  " COMPONENT Runtime)
if(UNINOTES_NEMOTRON)
  set(NEMOTRON_NAME
    "sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-1120ms-int8-2026-06-11")
  set(NEMOTRON_URL
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/${NEMOTRON_NAME}.tar.bz2")
  set(NEMOTRON_ARCHIVE_SHA
    "adbdd5e9fef87300c37cebfcfc4f1ebe56845c860c8a760af0a1dd65ce9beed3")
  set(NEMOTRON_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../build/nemotron")
  set(NEMOTRON_CACHE "${NEMOTRON_ROOT}/${NEMOTRON_NAME}")
  # nome, SHA-256 (gli stessi di lib/features/links/nemotron_model.dart)
  set(NEMOTRON_FILES
    "tokens.txt|729cc103155bafa785f9cd45746cd41cabe97eab7182fc04d594129587958f8a"
    "joiner.int8.onnx|4101c7c679a0bc30483794b27a059e34e79232aa2068d78d51231a22c8b0d7ce"
    "decoder.int8.onnx|19f9c98fc6d0a2c33a65a43b36fdb2e914c26c0aa9764be3aebc502a1e982fb0"
    "encoder.int8.onnx|2fff2166acaa535bd969fb223c1f0783d71029f143cb298bc54c2afe85abf772")
  # file già controllato (segno accanto con la stessa impronta): non si
  # rilegge ogni volta lo SHA-256 dei 658 MB dell'encoder
  function(nemotron_checked target sha out)
    set(have "")
    if(EXISTS "${target}" AND EXISTS "${target}.sha256")
      file(READ "${target}.sha256" have)
      string(STRIP "${have}" have)
    endif()
    if(NOT have STREQUAL sha AND EXISTS "${target}")
      file(SHA256 "${target}" have)
      if(have STREQUAL sha)
        file(WRITE "${target}.sha256" "${sha}")
      endif()
    endif()
    if(have STREQUAL sha)
      set(${out} TRUE PARENT_SCOPE)
    else()
      set(${out} FALSE PARENT_SCOPE)
    endif()
  endfunction()
  set(NEMOTRON_OK TRUE)
  foreach(entry IN LISTS NEMOTRON_FILES)
    string(REPLACE "|" ";" parts "${entry}")
    list(GET parts 0 name)
    list(GET parts 1 sha)
    nemotron_checked("${NEMOTRON_CACHE}/${name}" "${sha}" ok)
    if(NOT ok)
      set(NEMOTRON_OK FALSE)
    endif()
  endforeach()
  if(NOT NEMOTRON_OK)
    set(archive "${NEMOTRON_ROOT}/${NEMOTRON_NAME}.tar.bz2")
    set(have "")
    if(EXISTS "${archive}")
      file(SHA256 "${archive}" have)
    endif()
    if(NOT have STREQUAL NEMOTRON_ARCHIVE_SHA)
      message(STATUS "Scarico Nemotron: ${NEMOTRON_NAME}.tar.bz2")
      file(DOWNLOAD "${NEMOTRON_URL}" "${archive}.part"
        STATUS dl_status TLS_VERIFY ON TIMEOUT 1800)
      list(GET dl_status 0 dl_code)
      set(have "")
      if(dl_code EQUAL 0)
        file(SHA256 "${archive}.part" have)
      endif()
      if(have STREQUAL NEMOTRON_ARCHIVE_SHA)
        file(RENAME "${archive}.part" "${archive}")
      else()
        file(REMOVE "${archive}.part")
        message(WARNING "Nemotron: archivio non scaricato (${dl_status}): "
          "l'app scaricherà il modello alla prima registrazione.")
      endif()
    endif()
    if(have STREQUAL NEMOTRON_ARCHIVE_SHA)
      set(tmp "${NEMOTRON_ROOT}/estratto")
      file(REMOVE_RECURSE "${tmp}")
      file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${tmp}"
        PATTERNS "*.onnx" "*tokens.txt")
      file(MAKE_DIRECTORY "${NEMOTRON_CACHE}")
      set(NEMOTRON_OK TRUE)
      foreach(entry IN LISTS NEMOTRON_FILES)
        string(REPLACE "|" ";" parts "${entry}")
        list(GET parts 0 name)
        list(GET parts 1 sha)
        file(REMOVE "${NEMOTRON_CACHE}/${name}" "${NEMOTRON_CACHE}/${name}.sha256")
        if(EXISTS "${tmp}/${NEMOTRON_NAME}/${name}")
          file(RENAME "${tmp}/${NEMOTRON_NAME}/${name}" "${NEMOTRON_CACHE}/${name}")
        endif()
        nemotron_checked("${NEMOTRON_CACHE}/${name}" "${sha}" ok)
        if(NOT ok)
          message(WARNING "Nemotron: ${name} non corrisponde dopo l'estrazione: "
            "l'app scaricherà il modello alla prima registrazione.")
          set(NEMOTRON_OK FALSE)
        endif()
      endforeach()
      file(REMOVE_RECURSE "${tmp}")
      if(NEMOTRON_OK)
        file(REMOVE "${archive}")
      endif()
    endif()
  endif()
  if(NEMOTRON_OK)
    foreach(entry IN LISTS NEMOTRON_FILES)
      string(REPLACE "|" ";" parts "${entry}")
      list(GET parts 0 name)
      install(FILES "${NEMOTRON_CACHE}/${name}"
        DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/nemotron" COMPONENT Runtime)
    endforeach()
    set(LIC "${CMAKE_CURRENT_SOURCE_DIR}/../assets/licenses")
    install(FILES "${LIC}/OpenMDW-1.1.txt"
      DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/nemotron" RENAME "LICENSE.txt"
      COMPONENT Runtime)
    install(FILES "${LIC}/nemotron_NOTICE.txt"
      DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/nemotron" RENAME "NOTICE.txt"
      COMPONENT Runtime)
    install(FILES "${LIC}/onnxruntime_LICENSE.txt"
      DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/nemotron" COMPONENT Runtime)
    set(SHERPA_LICENSE
      "${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/.plugin_symlinks/sherpa_onnx_windows/LICENSE")
    if(EXISTS "${SHERPA_LICENSE}")
      install(FILES "${SHERPA_LICENSE}"
        DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/nemotron"
        RENAME "sherpa-onnx_LICENSE.txt" COMPONENT Runtime)
    endif()
  endif()
endif()

# Whisper small q5_1 (ggml-small-q5_1.bin, 181 MiB, pesi di OpenAI e
# conversione di whisper.cpp, MIT): INCLUSO nell'app desktop dal 24/10/2026
# come ripiego del testo dal vivo quando Nemotron non può girare (fino al
# 07/11/2026 ritrascriveva anche le frasi del motore di allora in un'altra
# lingua). Come Nemotron: si scarica una
# volta da Hugging Face (ggerganov/whisper.cpp) nella cache app/build/whisper/
# (fuori dal repository; la CI la conserva con actions/cache e la può
# riempire prima con tool/prepara_modello_whisper_desktop.py), si controlla
# lo SHA-256 e si installa in data/whisper/ accanto a uninotes.exe con il
# testo delle licenze; lo prendono UniNotes_setup.exe, lo zip e l'MSIX. Lo
# usa whisper.cpp dentro l'app (whisper_ggml) o whisper-cli, se scaricato.
# Se il download non riesce la build continua senza (senza Nemotron non c'è
# testo dal vivo). -DUNINOTES_WHISPER=OFF per non includerlo.
# Il vecchio modello base q5_1 (fino al 21/10/2026 in data/whisper/) non
# c'è più: una copia rimasta da una build precedente si toglie.
option(UNINOTES_WHISPER "Include il modello Whisper small q5_1 nell'app" ON)
install(CODE "
  file(REMOVE \"${INSTALL_BUNDLE_DATA_DIR}/whisper/ggml-base-q5_1.bin\")
  " COMPONENT Runtime)
if(UNINOTES_WHISPER)
  set(WHISPER_NAME "ggml-small-q5_1.bin")
  # SHA-256: impronta LFS di Hugging Face (la stessa di
  # lib/features/links/whisper_models.dart)
  set(WHISPER_SHA
    "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb")
  set(WHISPER_CACHE "${CMAKE_CURRENT_SOURCE_DIR}/../build/whisper")
  set(target "${WHISPER_CACHE}/${WHISPER_NAME}")
  set(stamp "${target}.sha256")
  set(have "")
  if(EXISTS "${target}" AND EXISTS "${stamp}")
    file(READ "${stamp}" have)
    string(STRIP "${have}" have)
  endif()
  if(NOT have STREQUAL WHISPER_SHA)
    if(EXISTS "${target}")
      file(SHA256 "${target}" have)
    endif()
    if(NOT have STREQUAL WHISPER_SHA)
      message(STATUS "Scarico Whisper: ${WHISPER_NAME}")
      file(DOWNLOAD
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_NAME}"
        "${target}.part" STATUS dl_status TLS_VERIFY ON TIMEOUT 1800)
      list(GET dl_status 0 dl_code)
      set(have "")
      if(dl_code EQUAL 0)
        file(SHA256 "${target}.part" have)
      endif()
      if(have STREQUAL WHISPER_SHA)
        file(RENAME "${target}.part" "${target}")
      else()
        file(REMOVE "${target}.part")
        message(WARNING "Whisper: ${WHISPER_NAME} non scaricato (${dl_status}): "
          "se Nemotron non può girare il testo dal vivo richiederà un "
          "modello Whisper scaricato.")
      endif()
    endif()
    if(have STREQUAL WHISPER_SHA)
      file(WRITE "${stamp}" "${WHISPER_SHA}")
    endif()
  endif()
  if(have STREQUAL WHISPER_SHA)
    install(FILES "${target}"
      DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/whisper" COMPONENT Runtime)
    install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../assets/licenses/whisper_LICENSE.txt"
      DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/whisper" RENAME "LICENSE.txt"
      COMPONENT Runtime)
  endif()
endif()
