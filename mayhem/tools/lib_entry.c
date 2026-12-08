/* Fixed object for the radlink-lib target: pulls seed_main out of the fuzzed library. */
int seed_main(void);
int lib_entry(void) { return seed_main(); }
