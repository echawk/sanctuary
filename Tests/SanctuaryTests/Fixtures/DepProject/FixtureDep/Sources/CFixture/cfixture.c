#include "cfixture.h"

static int counter;

int fixture_add(int a, int b) { return a + b; }

int fixture_tick(void) { return ++counter; }
