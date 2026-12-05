#ifndef CSMC_H
#define CSMC_H

/// The SMC key's value as a temperature in °C (sp78 or flt), or a value
/// below -100 when the key is missing or unreadable. Opens AppleSMC once.
double liang_smc_temperature(const char *key);

#endif
