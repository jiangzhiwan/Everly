param(
    [switch] $ChinaMirror,
    [switch] $ChinaDistribution,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]] $Tasks
)

$ErrorActionPreference = 'Stop'
$env:GRADLE_USER_HOME = 'D:\.gradle'
$env:ANDROID_USER_HOME = Join-Path $env:GRADLE_USER_HOME 'android'
$env:TEMP = Join-Path $env:GRADLE_USER_HOME 'temp'
$env:TMP = $env:TEMP
New-Item -ItemType Directory -Path $env:ANDROID_USER_HOME, $env:TEMP -Force | Out-Null

if ($env:JAVA_TOOL_OPTIONS -notmatch 'javax\.net\.ssl\.trustStoreType') {
    $env:JAVA_TOOL_OPTIONS = "$env:JAVA_TOOL_OPTIONS -Djavax.net.ssl.trustStoreType=Windows-ROOT".Trim()
}

if (!(Test-Path (Join-Path $PSScriptRoot 'local.properties')) -and
    !$env:ANDROID_HOME -and !$env:ANDROID_SDK_ROOT -and (Test-Path 'D:\AndroidSDK\platforms')) {
    $env:ANDROID_HOME = 'D:\AndroidSDK'
}

if (!$Tasks) {
    $Tasks = @(':app:assembleDebug', ':app:testDebugUnitTest')
}
if ($ChinaMirror) {
    $Tasks += '-Peverly.mavenMirror=cn'
}

Push-Location $PSScriptRoot
try {
    $version = '9.3.1'
    $installation = Join-Path $env:GRADLE_USER_HOME 'distributions'
    $gradle = Join-Path $installation "gradle-$version\bin\gradle.bat"
    if ($ChinaDistribution) {
        $expected = 'b266d5ff6b90eada6dc3b20cb090e3731302e553a27c5d3e4df1f0d76beaff06'
        $archive = Join-Path $env:GRADLE_USER_HOME "gradle-$version-bin.zip"
        if (!(Test-Path $gradle)) {
            if (!(Test-Path $archive) -or (Get-FileHash $archive -Algorithm SHA256).Hash -ne $expected) {
                curl.exe --fail --location --retry 2 --ssl-revoke-best-effort "https://mirrors.huaweicloud.com/gradle/gradle-$version-bin.zip" --output $archive
                if ($LASTEXITCODE -ne 0) { throw 'Gradle mirror download failed.' }
            }
            if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne $expected) {
                throw 'Gradle distribution SHA-256 verification failed.'
            }
            Expand-Archive -Path $archive -DestinationPath $installation -Force
        }
    }
    if (Test-Path $gradle) { & $gradle @Tasks }
    else { & .\gradlew.bat @Tasks }
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
