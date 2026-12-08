/* Seed program for the radbin/radlink corpora (see mayhem/tools/make_seeds.sh). */
struct point { int x, y; };
static int counter;
int weak_value __attribute__((weak));
int shared_common;
int add_points(struct point *a, struct point *b) { counter += 1; return a->x + b->x + a->y + b->y; }
int seed_main(void) { struct point p = {1, 2}, q = {3, 4}; return add_points(&p, &q) + weak_value + shared_common; }
int main(void) { return seed_main(); }
