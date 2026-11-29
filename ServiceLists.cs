namespace Shoy.Core.Tweaks
{
    /// <summary>Dienst- und Aufgabenlisten aus shoy 8.1 (unverändert übernommen).</summary>
    public static class ServiceLists
    {
        public static readonly string[] Safe =
        {
            "DiagTrack", "dmwappushservice", "diagnosticshub.standardcollector.service", "WerSvc", "MapsBroker", "lfsvc",
            "RetailDemo", "Fax", "WMPNetworkSvc", "RemoteRegistry", "NvTelemetryContainer", "wisvc", "AJRouter",
            "BcastDVRUserService", "WpcMonSvc", "lltdsvc"
        };

        public static readonly string[] Extra =
        {
            "WSearch", "Spooler", "PrintNotify", "PrintWorkflowUserSvc", "PcaSvc", "SSDPSRV", "upnphost", "fdPHost", "FDResPub",
            "XblAuthManager", "XblGameSave", "XboxNetApiSvc", "XboxGipSvc", "GamingServices", "GamingServicesNet", "DoSvc",
            "DusmSvc", "DPS", "WdiServiceHost", "WdiSystemHost", "diagsvc", "TroubleshootingSvc", "CDPSvc", "CDPUserSvc",
            "OneSyncSvc", "PimIndexMaintenanceSvc", "UnistoreSvc", "UserDataSvc", "MessagingService", "CaptureService",
            "DevicePickerUserSvc", "NPSMSvc", "UdkUserSvc", "LanmanServer", "p2pimsvc", "p2psvc", "PNRPsvc", "PNRPAutoReg",
            "TermService", "UmRdpService", "SessionEnv", "WinRM", "Wecsvc", "TrkWks"
        };

        public static readonly string[] Hardware =
        {
            "bthserv", "BthAvctpSvc", "BTAGService", "BluetoothUserService", "DevicesFlowUserSvc",
            "WlanSvc", "wcncsvc", "WFDSConMgrSvc", "WbioSrvc", "TabletInputService",
            "SensorService", "SensrSvc", "SensorDataService", "WwanSvc"
        };

        public static readonly string[] Ultra =
        {
            "ALG", "AppMgmt", "AppReadiness", "AppVClient", "UevAgentService", "AssignedAccessManagerSvc", "autotimesvc", "AxInstSV",
            "CertPropSvc", "CscService", "dcsvc", "DmEnrollmentSvc", "EntAppSvc", "fhsvc", "icssvc", "KtmRm", "lmhosts",
            "MixedRealityOpenXRSvc", "VacSvc", "spectrum", "perceptionsimulation", "SharedRealitySvc",
            "MSDTC", "MSiSCSI", "NaturalAuthentication", "NcaSvc", "NcdAutoSetup", "Netlogon", "NetSetupSvc", "NetTcpPortSharing",
            "PerfHost", "PhoneSvc", "pla", "PrintDeviceConfigurationService", "PrintScanBrokerService",
            "RasAuto", "RemoteAccess", "RpcLocator", "SCardSvr", "ScDeviceEnum", "SCPolicySvc", "SEMgrSvc", "shpamsvc", "SmsRouter", "SNMPTRAP",
            "StiSvc", "WiaRpc", "svsvc", "TapiSrv", "TieringEngineService", "tzautoupdate", "WalletService", "WarpJITSvc", "wbengine",
            "WebClient", "WEPHOSTSVC", "wercplsupport", "wlpasvc", "workfolderssvc", "WManSvc",
            "InstallService", "WSService", "LicenseManager", "ClipSVC", "McpManagementService"
        };

        public static readonly string[] UltraGuest =
        {
            "HvHost", "vmickvpexchange", "vmicguestinterface", "vmicshutdown", "vmicheartbeat", "vmicvmsession", "vmicrdv", "vmictimesync", "vmicvss"
        };

        public static readonly string[] Vendor =
        {
            "edgeupdate", "edgeupdatem", "MicrosoftEdgeElevationService", "gupdate", "gupdatem", "GoogleChromeElevationService",
            "AdobeARMservice", "AdobeUpdateService", "AGSService", "AGMService",
            "AarSvc", "cbdhsvc", "SharedAccess", "wmiApSrv", "ssh-agent", "sshd"
        };

        public static readonly string[] TasksTelemetry =
        {
            @"\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser",
            @"\Microsoft\Windows\Application Experience\ProgramDataUpdater",
            @"\Microsoft\Windows\Application Experience\StartupAppTask",
            @"\Microsoft\Windows\Customer Experience Improvement Program\Consolidator",
            @"\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask",
            @"\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip",
            @"\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector",
            @"\Microsoft\Windows\Windows Error Reporting\QueueReporting",
            @"\Microsoft\Windows\Feedback\Siuf\DmClient",
            @"\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload",
            @"\Microsoft\Windows\Maps\MapsToastTask",
            @"\Microsoft\Windows\Maps\MapsUpdateTask",
            @"\Microsoft\Windows\Autochk\Proxy",
            @"\Microsoft\Windows\NetTrace\GatherNetworkInfo",
            @"\Microsoft\Windows\Power Efficiency Diagnostics\AnalyzeSystem"
        };

        public static readonly string[] TasksExtra =
        {
            @"\Microsoft\Windows\Application Experience\PcaPatchDbTask",
            @"\Microsoft\Windows\Application Experience\MareBackup",
            @"\Microsoft\Windows\Diagnosis\Scheduled",
            @"\Microsoft\Windows\DiskFootprint\Diagnostics",
            @"\Microsoft\Windows\Shell\FamilySafetyMonitor",
            @"\Microsoft\Windows\Shell\FamilySafetyRefreshTask",
            @"\Microsoft\Windows\SettingSync\BackgroundUploadTask",
            @"\Microsoft\Windows\SettingSync\NetworkStateChangeTask",
            @"\Microsoft\Windows\Speech\SpeechModelDownloadTask",
            @"\Microsoft\Windows\Work Folders\Work Folders Logon Synchronization",
            @"\Microsoft\Windows\Work Folders\Work Folders Maintenance Work",
            @"\Microsoft\Windows\ErrorDetails\EnableErrorDetailsUpdate",
            @"\Microsoft\Windows\ErrorDetails\ErrorDetailsUpdate",
            @"\Microsoft\Windows\Location\Notifications",
            @"\Microsoft\Windows\Location\WindowsActionDialog",
            @"\Microsoft\Windows\Mobile Broadband Accounts\MNO Metadata Parser",
            @"\Microsoft\Windows\RetailDemo\CleanupOfflineContent",
            @"\Microsoft\Windows\Windows Media Sharing\UpdateLibrary",
            @"\Microsoft\Windows\WDI\ResolutionHost",
            @"\Microsoft\Windows\Printing\EduPrintProv",
            @"\Microsoft\Windows\Printing\PrinterCleanupTask",
            @"\Microsoft\Windows\Flighting\OneSettings\RefreshCache",
            @"\Microsoft\Windows\Maintenance\WinSAT",
            @"\Microsoft\Windows\MemoryDiagnostic\ProcessMemoryDiagnosticEvents",
            @"\Microsoft\Windows\MemoryDiagnostic\RunFullMemoryDiagnostic",
            @"\Microsoft\Windows\Sysmain\ResPriStaticDbSync",
            @"\Microsoft\Windows\Sysmain\WsSwapAssessmentTask",
            @"\Microsoft\Windows\UNP\RunUpdateNotificationMgr",
            @"\Microsoft\Windows\SpacePort\SpaceAgentTask",
            @"\Microsoft\Windows\SpacePort\SpaceManagerTask",
            @"\Microsoft\Windows\PI\Sqm-Tasks",
            @"\Microsoft\Windows\Customer Experience Improvement Program\HypervisorFlightingTask"
        };

        public static readonly string[] TaskLeafWildcards =
        {
            "NvTm*", "NvDriverUpdateCheck*", "NvProfileUpdater*", "NvNodeLauncher*", "GoogleUpdate*", "MicrosoftEdgeUpdate*", "OneDrive*", "Adobe*"
        };

        public static readonly string[] StartupJunk =
        {
            "OneDrive*", "Teams*", "com.squirrel.*", "Spotify*", "Skype*", "iTunesHelper*", "AdobeAAMUpdater*", "Adobe*Updater*", "AcroTray*",
            "Adobe Acrobat*", "SunJavaUpdateSched", "JavaUpdate*", "CCleaner*", "GoogleChromeAutoLaunch*", "BraveSoftware*", "OperaAutoLaunch*",
            "MicrosoftEdgeAutoLaunch*", "Cortana*", "YourPhone*", "Phone Link*"
        };
    }
}
