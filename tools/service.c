// Embedded, isolated interpreter. Never use a user site, PATH or external Python.
#include <Python.h>
#include <limits.h>
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    char home[PATH_MAX], script[PATH_MAX];
    if (snprintf(home, sizeof(home), "%s/runtime", argv[1]) >= PATH_MAX ||
        snprintf(script, sizeof(script), "%s/server.py", argv[1]) >= PATH_MAX) return 2;
    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.site_import = 0;
    config.write_bytecode = 0;
    config.buffered_stdio = 0;
    config.install_signal_handlers = 1;
    PyStatus status = PyConfig_SetBytesString(&config, &config.home, home);
    if (!PyStatus_Exception(status))
        status = PyConfig_SetBytesString(&config, &config.run_filename, script);
    if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) Py_ExitStatusException(status);
    return Py_RunMain();
}
