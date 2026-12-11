param([switch]$Check)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = 'https://github.com/Kelevra99/route-desk-server/releases'
$key = '<RSAKeyValue><Modulus>xN9r4V7jTjuscfDIatqXD/Xa69LBm6SxCQlETqAHP9djD7KUr5cv1rjZEuesi7ndpV0D9PwGfeu6/x8hc7DxMpOna7w9BCtGpD/L+ngqSWwU4NXngcv+jfElLjl2m/uAXTELoZNAEDP2tHPBNyBfFW5SiXRIyqKWaK2gLEe83xYzcSLcgXm3N0JzCV9ZOnXeBN5EUv/arOf1xDVIpGg1n6Y9/6H34Yyfuqwc8TqwwWTbaqONzvB1UFUl/wEhtUGXHxp+R2cmiQWwX5YlHSlgnIGaFXFHgV5k+pbfZlwB2Iwbrt96mlKou82ugz9NtpNevT8LvxeDqZG16/O1JIhCRAjqGTKR5z9cHYBwgbjrJRrmsK3aB8QNz6mIpQ2f5v8FJnFrMA/+9UHqZengY/2tbLEuNmIpDfuwTb1QzjBXFCAiyxO6Vc9D04qv8/sc06MOC9FUW4V+2UdQq8deSaz5B/wTVj/2JCBnZFP9ZNut7ZH2qUupdvplmufih5E+cPYV</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
$rdManifest = "$root/latest/download/route-desk.json?rd_check=$([guid]::NewGuid().ToString('N'))"
$doc = Invoke-RestMethod -UseBasicParsing -Uri $rdManifest -TimeoutSec 30
if ($doc -is [string]) { $doc = $doc | ConvertFrom-Json }
$data = [Convert]::FromBase64String($doc.Payload)
$signature = [Convert]::FromBase64String($doc.Signature)
$rsa = [Security.Cryptography.RSA]::Create()
try {
    $rsa.FromXmlString($key)
    if (!$rsa.VerifyData($data,$signature,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)) {
        throw 'Invalid Route Desk release signature.'
    }
} finally { $rsa.Dispose() }
$release = [Text.Encoding]::UTF8.GetString($data) | ConvertFrom-Json
$number = '\A[0-9]{1,4}(\.[0-9]{1,4}){2}\z'
if ($release.Product -cne 'RouteDesk-GitHub-v1' -or $release.Version -notmatch $number -or
    $release.WindowsVersion -notmatch $number -or $release.WindowsSha256 -cnotmatch '\A[a-f0-9]{64}\z') {
    throw 'Invalid Route Desk release metadata.'
}
$file = Join-Path $env:TEMP ('RouteDeskSetup-'+[guid]::NewGuid()+'.exe')
try {
    $url = "$root/download/v$($release.Version)/RouteDeskSetup-$($release.WindowsVersion).exe"
    Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 120 -OutFile $file
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $release.WindowsSha256) {
        throw 'Route Desk SHA256 mismatch.'
    }
    if ($Check) { "Route Desk $($release.WindowsVersion) verified. No installation requested."; return }
    $setup = Start-Process -FilePath $file -PassThru
    $setup.WaitForExit()
    if ($setup.ExitCode -ne 0) { throw "Route Desk setup exit code $($setup.ExitCode). See %LOCALAPPDATA%\Route Desk\setup.log" }
} finally {
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
}
