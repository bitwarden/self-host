param (
    [string]$outputDir = "..\.",
    [string]$coreVersion = "latest",
    [string]$webVersion = "latest",
    [string]$keyConnectorVersion = "latest",
    [switch] $install,
    [switch] $start,
    [switch] $restart,
    [switch] $stop,
    [switch] $pull,
    [switch] $updateconf,
    [switch] $uninstall,
    [switch] $renewcert,
    [switch] $updatedb,
    [switch] $update,
    [switch] $rebuild
)

# Setup

$dockerDir = "${outputDir}\docker"
$envDir = "${outputDir}\env"
$setupQuiet = 0
$qFlag = ""
$quietPullFlag = ""
$certbotHttpPort = "80"
$certbotHttpsPort = "443"
if ($env:BITWARDEN_QUIET -eq "true") {
    $setupQuiet = 1
    $qFlag = " -q"
    $quietPullFlag = " --quiet-pull"
}
if ("${env:BITWARDEN_CERTBOT_HTTP_PORT}" -ne "") {
    $certbotHttpPort = $env:BITWARDEN_CERTBOT_HTTP_PORT
}
if ("${env:BITWARDEN_CERTBOT_HTTPS_PORT}" -ne "") {
    $certbotHttpsPort = $env:BITWARDEN_CERTBOT_HTTPS_PORT
}

# Functions

function Install() {
    [string]$letsEncrypt = "n"
    Write-Host "(!) " -f cyan -nonewline
    [string]$domain = $( Read-Host "Enter the domain name for your Bitwarden instance (ex. bitwarden.example.com)" )
    echo ""

    if ($domain -eq "") {
        $domain = "localhost"
    }

    if ($domain -ne "localhost") {
        Write-Host "(!) " -f cyan -nonewline
        $letsEncrypt = $( Read-Host "Do you want to use Let's Encrypt to generate a free SSL certificate? (y/n)" )
        echo ""

        if ($letsEncrypt -eq "y") {

            $letsEncryptPath = "${outputDir}/letsencrypt"
            if (!(Test-Path -Path $letsEncryptPath )) {
                New-Item -ItemType directory -Path $letsEncryptPath | Out-Null
            }
            Invoke-Expression ("docker pull{0} certbot/certbot" -f "") #TODO: qFlag
            $certbotExp = "docker run -it --rm --name certbot -p ${certbotHttpsPort}:443 -p ${certbotHttpPort}:80 " + `
                "-v ${outputDir}/letsencrypt:/etc/letsencrypt/ certbot/certbot " + `
                "certonly{0} --standalone --noninteractive --agree-tos --preferred-challenges http " + `
                "-d ${domain} --logs-dir /etc/letsencrypt/logs"
            Invoke-Expression ($certbotExp -f $qFlag)
        }
    }

    Write-Host "(!) " -f cyan -nonewline
    [string]$database = $( Read-Host "Enter the database name for your Bitwarden instance (ex. vault): ")
    echo ""

    if ($database -eq "") {
        $database = "vault"
    }

    Pull-Setup
    docker run -it --rm --name setup -v ${outputDir}:/bitwarden ghcr.io/bitwarden/setup:$coreVersion `
        /app/Setup -install 1 -domain ${domain} -letsencrypt ${letsEncrypt} `
        -os win -corev $coreVersion -webv $webVersion -keyconnectorv $keyConnectorVersion -q $setupQuiet -dbname "$database"
}

function Docker-Compose-Up {
    Docker-Compose-Files
    Docker-Compose-Volumes
    Invoke-Expression ("docker-compose up -d{0}" -f $quietPullFlag)
}

function Docker-Compose-Down {
    Docker-Compose-Files
    if ((Invoke-Expression ("docker-compose ps{0}" -f "") | Measure-Object -Line).lines -gt 2 ) {
        Invoke-Expression ("docker-compose down{0}" -f "") #TODO: qFlag
    }
}

function Docker-Compose-Pull {
    Docker-Compose-Files
    Invoke-Expression ("docker-compose pull{0}" -f $qFlag)
}

function Docker-Compose-Files {
    if (Test-Path -Path "${dockerDir}\docker-compose.override.yml" -PathType leaf) {
        $env:COMPOSE_FILE = "${dockerDir}\docker-compose.yml;${dockerDir}\docker-compose.override.yml"
    }
    else {
        $env:COMPOSE_FILE = "${dockerDir}\docker-compose.yml"
    }
    $env:COMPOSE_HTTP_TIMEOUT = "300"
}

function Docker-Compose-Volumes {
    Create-Dir "core"
    Create-Dir "core/attachments"
    Create-Dir "logs"
    Create-Dir "logs/admin"
    Create-Dir "logs/api"
    Create-Dir "logs/events"
    Create-Dir "logs/icons"
    Create-Dir "logs/identity"
    Create-Dir "logs/mssql"
    Create-Dir "logs/nginx"
    Create-Dir "logs/notifications"
    Create-Dir "logs/sso"
    Create-Dir "logs/portal"
    Create-Dir "mssql/backups"
    Create-Dir "mssql/data"
    Create-Dir "rabbitmq/data"
}

function Create-Dir($str) {
    $outPath = "${outputDir}/$str"
    if (!(Test-Path -Path $outPath )) {
        Write-Line "Creating directory $outPath"
        New-Item -ItemType directory -Path $outPath | Out-Null
    }
}

function Docker-Prune {
    docker image prune --all --force --filter="label=com.bitwarden.product=bitwarden"
}

function Update-Lets-Encrypt {
    if (Test-Path -Path "${outputDir}\letsencrypt\live") {
        Invoke-Expression ("docker pull{0} certbot/certbot" -f "") #TODO: qFlag
        $certbotExp = "docker run -it --rm --name certbot -p ${certbotHttpsPort}:443 -p ${certbotHttpPort}:80 " + `
            "-v ${outputDir}/letsencrypt:/etc/letsencrypt/ certbot/certbot " + `
            "renew{0} --logs-dir /etc/letsencrypt/logs" -f $qFlag
        Invoke-Expression $certbotExp
    }
}

function Force-Update-Lets-Encrypt {
    if (Test-Path -Path "${outputDir}\letsencrypt\live") {
        Invoke-Expression ("docker pull{0} certbot/certbot" -f "") #TODO: qFlag
        $certbotExp = "docker run -it --rm --name certbot -p ${certbotHttpsPort}:443 -p ${certbotHttpPort}:80 " + `
            "-v ${outputDir}/letsencrypt:/etc/letsencrypt/ certbot/certbot " + `
            "renew{0} --logs-dir /etc/letsencrypt/logs --force-renew" -f $qFlag
        Invoke-Expression $certbotExp
    }
}

function Reload-Nginx {
    Docker-Compose-Files
    $nginxId = docker-compose ps -q nginx
    if (-not $nginxId) {
        Write-Host "nginx is not running. The certificate will be loaded when it starts."
        return
    }

    # certbot writes renewed keys as root, but nginx runs as the bitwarden user
    docker exec $nginxId chown -R bitwarden:bitwarden /etc/letsencrypt

    # Run as root, nginx -s reload exits 0 even when nginx can't load the new key, so test as the bitwarden user first
    docker exec -u bitwarden $nginxId nginx -t -q
    if ($LASTEXITCODE -ne 0) {
        Exit 1
    }
    # nginx -t doesn't catch a key of a different type to the certificate (e.g. an RSA key with an ECDSA
    # certificate): the reload succeeds and every TLS handshake then fails. Compare the public keys first.
    # The nginx image has no openssl, so this and the served certificate check run in the certbot image.
    $certPath = (docker exec $nginxId cat /etc/nginx/conf.d/default.conf |
        Select-String '^\s*ssl_certificate\s+(.*);').Matches[0].Groups[1].Value
    $keyPath = (docker exec $nginxId cat /etc/nginx/conf.d/default.conf |
        Select-String '^\s*ssl_certificate_key\s+(.*);').Matches[0].Groups[1].Value
    $certPub = docker run --rm -v ${outputDir}/letsencrypt:/etc/letsencrypt:ro --entrypoint openssl `
        certbot/certbot x509 -noout -pubkey -in $certPath
    $keyPub = docker run --rm -v ${outputDir}/letsencrypt:/etc/letsencrypt:ro --entrypoint openssl `
        certbot/certbot pkey -pubout -in $keyPath
    if (-not $certPub -or (($certPub -join "`n") -ne ($keyPub -join "`n"))) {
        Write-Host "The certificate and private key don't match. Not reloading nginx." -f red
        Exit 1
    }

    docker exec $nginxId nginx -s reload

    $expected = docker run --rm -v ${outputDir}/letsencrypt:/etc/letsencrypt:ro --entrypoint openssl `
        certbot/certbot x509 -noout -fingerprint -sha256 -in $certPath
    foreach ($i in 1..5) {
        $served = docker run --rm --network container:$nginxId --entrypoint sh certbot/certbot -c `
            'openssl s_client -connect localhost:8443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null'
        if ($served -eq $expected) {
            return
        }
        Start-Sleep -s 1
    }
    Write-Host "nginx is not serving the renewed certificate. Check ${outputDir}\logs\nginx\error.log" -f red
    Exit 1
}

function Update-Database {
    Pull-Setup
    Docker-Compose-Files

    # only use container network driver if using the included mssql image
    $dockerNetworkArgs = ""
    if (Select-String -Path ${envDir}\global.override.env -Pattern 'Data Source=tcp:mssql,1433') {
        $mssqlId = docker-compose ps -q mssql
        $dockerNetworkArgs = "--network container:$mssqlId"
    }

    docker run -it --rm --name setup $dockerNetworkArgs `
        -v ${outputDir}:/bitwarden ghcr.io/bitwarden/setup:$coreVersion `
        /app/Setup -update 1 -db 1 -os win -corev $coreVersion -webv $webVersion `
        -keyconnectorv $keyConnectorVersion -q $setupQuiet
    Write-Line "Database update complete"
}

function Update([switch] $withpull) {
    if ($withpull) {
        Pull-Setup
    }
    docker run -it --rm --name setup -v ${outputDir}:/bitwarden ghcr.io/bitwarden/setup:$coreVersion `
        /app/Setup -update 1 -os win -corev $coreVersion -webv $webVersion `
        -keyconnectorv $keyConnectorVersion -q $setupQuiet
}

function Uninstall() {
    $keepDatabase = $(Write-Host "(WARNING: UNINSTALL STARTED) Would you like to save the database files? (y/n)" -f red -nonewline) + $(Read-host)
    if ($keepDatabase -eq "y") {
        Write-Host "Saving database."
        Compress-Archive -Path "${outputDir}\mssql" -DestinationPath ".\bitwarden_database.zip"
        Write-Host "(SAVED DATABASE FILES: YES) `n(WARNING: ALL DATA WILL BE REMOVED, INCLUDING THE FOLDER $outputDir) " -f red -nonewline
        $uninstallAction = $( Read-Host "Are you sure you want to uninstall Bitwarden? (y/n)" )
    } else {
        Write-Host "(WARNING: ALL DATA WILL BE REMOVED, INCLUDING THE FOLDER $outputDir) " -f red -nonewline
        $uninstallAction = $( Read-Host "Are you sure you want to uninstall Bitwarden? (y/n)" )
    }

    if ($uninstallAction -eq "y") {
        Write-Host "uninstalling Bitwarden..."
        Docker-Compose-Down
        Write-Host "Removing $outputDir"
        Remove-Item -Path $outputDir -Force -Recurse
        Write-Host "Bitwarden uninstall complete!"
    } else {
        Write-Host "Bitwarden uninstall canceled."
        Exit
    }

    Write-Host "(!) " -f red -nonewline
    $purgeAction = $( Read-Host "Would you like to purge all local Bitwarden container images? (y/n)" )

    if ($purgeAction -eq "y") {
        Docker-Prune
    }
}

function Print-Environment {
    Pull-Setup
    docker run -it --rm --name setup -v ${outputDir}:/bitwarden ghcr.io/bitwarden/setup:$coreVersion `
        /app/Setup -printenv 1 -os win -corev $coreVersion -webv $webVersion `
        -keyconnectorv $keyConnectorVersion -q $setupQuiet
}

function Restart {
    Docker-Compose-Down
    Docker-Compose-Pull
    Update-Lets-Encrypt
    Docker-Compose-Up
    Print-Environment
}

function Cert-Restart {
    Docker-Compose-Down
    Docker-Compose-Pull
    Force-Update-Lets-Encrypt
    Docker-Compose-Up
    Print-Environment
}

function Pull-Setup {
    Invoke-Expression ("docker pull{0} ghcr.io/bitwarden/setup:${coreVersion}" -f "") #TODO: qFlag
}

function Write-Line($str) {
    if ($env:BITWARDEN_QUIET -ne "true") {
        Write-Host $str
    }
}

# Commands

if ($install) {
    Install
}
elseif ($start -Or $restart) {
    Restart
}
elseif ($pull) {
    Docker-Compose-Pull
}
elseif ($stop) {
    Docker-Compose-Down
}
elseif ($renewcert) {
    Cert-Restart
}
elseif ($updateconf) {
    Docker-Compose-Down
    Update -withpull
}
elseif ($updatedb) {
    Update-Database
}
elseif ($update) {
    Docker-Compose-Down
    Update -withpull
    Restart
    Docker-Prune
    Write-Line "Pausing 60 seconds for database to come online. Please wait..."
    Start-Sleep -s 60
    Update-Database
}
elseif ($uninstall) {
    Docker-Compose-Down
    Uninstall
}
elseif ($rebuild) {
    Docker-Compose-Down
    Update
}
