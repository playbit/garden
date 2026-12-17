/* Private experiment, only on Source's existing init connection. */
struct checked_export {
    struct build_export request;
    uint8_t             source[32], declaration[32], boot[32];
};
