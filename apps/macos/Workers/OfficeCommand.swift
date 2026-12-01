import Darwin

// Use the upstream CLI inside the background-only worker's application identity.
sal_detail_initialize(CommandLine.argc, CommandLine.unsafeArgv)
let status = soffice_main()
sal_detail_deinitialize()
exit(status)
