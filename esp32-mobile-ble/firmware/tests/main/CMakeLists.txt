idf_component_register(SRCS "test_main.c" INCLUDE_DIRS "${CMAKE_CURRENT_BINARY_DIR}"
                       PRIV_REQUIRES unity ble_protocol device_state simulator pairing_policy)

# Turn the shared golden vectors into C strings.
if(NOT CMAKE_BUILD_EARLY_EXPANSION)
    set(json "${CMAKE_CURRENT_LIST_DIR}/../../../test_vectors/protocol_v1.json")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${json}")
    file(READ "${json}" text)
    string(REGEX REPLACE "\"([a-z0-9_]+)\": \"([0-9a-f]+)\",?" "#define VEC_\\1 \"\\2\"" text "${text}")
    string(REGEX REPLACE "[{}]" "" text "${text}")
    file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/golden_vectors.h" CONTENT "${text}" @ONLY)
endif()
