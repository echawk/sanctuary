#ifndef CFIXTURE_H
#define CFIXTURE_H

/// Adds two numbers; touches nothing else.
int fixture_add(int a, int b);

/// Reads a counter the C side keeps.
int fixture_tick(void);

#endif
