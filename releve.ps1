# GetRich : lit l'HV directement sur l'API officielle de Blizzard (Forever EU, Normal, Horde)
# La clé est demandée une fois, puis gardée chiffrée par Windows HORS du dossier du jeu :
#   %APPDATA%\GetRich\blizzard.xml   (lisible seulement par ton compte Windows sur ce PC)
# Le même script tourne toutes les heures sur GitHub (dépôt claudinours/getrich, fichier releve.ps1) :
# la clé vient alors des « secrets » du dépôt.
param([switch]$Demander)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ruleset = 2                      # tous les rulesets renvoient les mêmes HV
$maison  = 114                    # HV Horde du méga-serveur Normal
$base    = 'https://eu.api.blizzard.com/data/wow'
$espace  = 'namespace=dynamic-forever-eu'
$jeton   = 'https://oauth.battle.net/token'

$ici   = Split-Path -Parent $MyInvocation.MyCommand.Path
$cache = Join-Path $ici 'blizzard_cache'
$jours = Join-Path $cache 'jours'
$surGitHub = [bool]$env:GITHUB_ACTIONS
if (-not $surGitHub) {
    $dossierCle = Join-Path $env:APPDATA 'GetRich'
    $fichierCle = Join-Path $dossierCle 'blizzard.xml'
}
$inv = [Globalization.CultureInfo]::InvariantCulture
$ventesGitHub = 'https://raw.githubusercontent.com/claudinours/getrich/donnees/ventes.lua'

# une seule lecture à la fois (tâche horaire et application Windows)
$verrou = New-Object Threading.Mutex($false, 'Local\GetRichBlizzard')
try { $libre = $verrou.WaitOne(0) } catch [Threading.AbandonedMutexException] { $libre = $true }
if (-not $libre) { if ($Demander) { Write-Host "Une mise à jour est déjà en cours, réessaie dans une minute." }; exit 0 }

function Noter($texte) {
    try { Set-Content -Path (Join-Path $cache 'dernier.txt') -Value "$((Get-Date).ToString('yyyy-MM-dd HH:mm')) $texte" } catch { }
}

function Jeton($cle) {
    $paire = '{0}:{1}' -f $cle.UserName.Trim(), $cle.GetNetworkCredential().Password.Trim()
    $basic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($paire))
    $r = Invoke-RestMethod -Uri $jeton -Method Post -Headers @{ Authorization = "Basic $basic" } -Body @{ grant_type = 'client_credentials' } -TimeoutSec 60
    return $r.access_token
}

# télécharge une adresse de l'API dans un fichier temporaire ; renvoie le contenu et sa date
function Lire($chemin, $acces) {
    $tmp = Join-Path $cache 'reponse.tmp'
    $url = "$base$chemin`?$espace"
    try {
        $r = Invoke-WebRequest -Uri $url -Headers @{ Authorization = "Bearer $acces" } -OutFile $tmp -PassThru -UseBasicParsing -TimeoutSec 120
    } catch {
        throw "$($_.Exception.Message) [$chemin]"
    }
    $texte = [IO.File]::ReadAllText($tmp)
    Remove-Item -Force $tmp
    return @{ texte = $texte; date = [string]$r.Headers['Last-Modified'] }
}

# ventes sûres entre deux relevés (lignes « clé;objet;quantité;prix;temps restant »).
# Comptées : quantité entamée, ou annonce disparue qui ne pouvait pas avoir expiré, parmi les moins chères,
# et non remplacée par une nouvelle annonce du même objet, même quantité, au même prix ou moins cher (repost).
# C'est un minimum : une vente d'annonce « court » ou « moyen » ne se distingue pas d'une expiration.
# prix arrondi à 3 chiffres, pour regrouper les ventes par palier
function Arrondir-Prix([long]$p) {
    if ($p -lt 1000) { return $p }
    $pas = [long][Math]::Pow(10, [Math]::Floor([Math]::Log10($p)) - 2)
    return [long]($p - $p % $pas)
}

function Estimer-Ventes($avant, $courant, $ecarts, $paliers) {
    $resteMini = @{ LONG = 2.0; VERY_LONG = 12.0; MEDIUM = 0.5; SHORT = 0.0 }   # heures garanties par tranche
    $vendus = @{}; $anciennes = @{}; $minAvant = @{}; $parties = @{}; $neuves = @{}
    foreach ($ligne in $avant) {
        $z = $ligne.Split(';')
        if ($z.Length -lt 5) { continue }
        $anciennes[$z[0]] = $z
        $cle = $z[0].Substring(0, 1) + $z[1]; $p = [long]$z[3]
        if (-not $minAvant.ContainsKey($cle) -or $p -lt $minAvant[$cle]) { $minAvant[$cle] = $p }
    }
    foreach ($k in $courant.Keys) {
        if ($anciennes.ContainsKey($k)) { continue }
        $z = $courant[$k].Split(';')
        $g = $k.Substring(0, 1) + ';' + $z[1] + ';' + $z[2]
        if (-not $neuves.ContainsKey($g)) { $neuves[$g] = New-Object 'System.Collections.Generic.List[long]' }
        $neuves[$g].Add([long]$z[3])
    }
    foreach ($k in $anciennes.Keys) {
        $z = $anciennes[$k]; $src = $k.Substring(0, 1)
        $ecart = [double]$ecarts[$src]
        if ($ecart -le 0 -or $ecart -gt 2.5) { continue }      # pas de nouveau relevé, ou trou trop long
        $id = [long]$z[1]; $q = [long]$z[2]
        if ($courant.ContainsKey($k)) {
            $sorti = $q - [long]($courant[$k].Split(';')[2])
            if ($sorti -gt 0) {
                $vendus[$id] = [long]$vendus[$id] + $sorti
                $pal = "$id;$(Arrondir-Prix ([long]$z[3]))"; $paliers[$pal] = [long]$paliers[$pal] + $sorti
            }
        } elseif ([double]$resteMini[$z[4]] -gt $ecart -and [long]$z[3] -le $minAvant["$src$id"] * 1.05) {
            $g = $src + ';' + $z[1] + ';' + $z[2]
            if (-not $parties.ContainsKey($g)) { $parties[$g] = New-Object 'System.Collections.Generic.List[long]' }
            $parties[$g].Add([long]$z[3])
        }
    }
    foreach ($g in $parties.Keys) {
        $p = $parties[$g].ToArray(); [Array]::Sort($p)
        $n = @(); if ($neuves.ContainsKey($g)) { $n = $neuves[$g].ToArray(); [Array]::Sort($n) }
        $j = 0
        $morceaux = $g.Split(';'); $id = [long]$morceaux[1]; $q = [long]$morceaux[2]
        foreach ($prix in $p) {
            if ($j -lt $n.Length -and $n[$j] -le $prix * 1.05) { $j++; continue }   # reposté
            $vendus[$id] = [long]$vendus[$id] + $q
            $pal = "$id;$(Arrondir-Prix $prix)"; $paliers[$pal] = [long]$paliers[$pal] + $q
        }
    }
    return $vendus
}

function Heures-Entre($avant, $apres) {
    try { return ([DateTimeOffset]::Parse($apres, $inv) - [DateTimeOffset]::Parse($avant, $inv)).TotalHours } catch { return 0.0 }
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    New-Item -ItemType Directory -Force -Path $cache, $jours | Out-Null

    # --- la clé ---
    if ($surGitHub) {
        if (-not $env:BLIZZARD_CLIENT_ID -or -not $env:BLIZZARD_CLIENT_SECRET) {
            Write-Host "Les secrets BLIZZARD_CLIENT_ID et BLIZZARD_CLIENT_SECRET ne sont pas encore ajoutés au dépôt."
            exit 0
        }
        $secret = ConvertTo-SecureString $env:BLIZZARD_CLIENT_SECRET.Trim() -AsPlainText -Force
        $acces = Jeton (New-Object System.Management.Automation.PSCredential($env:BLIZZARD_CLIENT_ID.Trim(), $secret))
    } elseif (-not (Test-Path $fichierCle)) {
        if (-not $Demander) { exit 0 }     # pas encore configuré : la mise à jour horaire ne fait rien
        # saisie dans cette fenêtre (pas de boîte de dialogue : elle pouvait rester invisible)
        Write-Host "Colle avec un CLIC DROIT dans cette fenêtre, puis Entrée."
        $idClient = ([string](Read-Host "Client ID")).Trim()
        $secret = Read-Host "Client Secret (affiché en étoiles)" -AsSecureString
        if (-not $idClient -or $secret.Length -lt 10) { Write-Host "Saisie incomplète ($($secret.Length) caractères pour le secret). Relance et colle avec un clic droit."; exit 1 }
        $cle = New-Object System.Management.Automation.PSCredential($idClient, $secret)
        try { $acces = Jeton $cle } catch { throw "Blizzard refuse cette clé ($($_.Exception.Message)). Rien n'est enregistré, relance pour réessayer." }
        New-Item -ItemType Directory -Force -Path $dossierCle | Out-Null
        $cle | Export-Clixml -Path $fichierCle
        Write-Host "Clé acceptée et enregistrée (chiffrée)." -ForegroundColor Green
    } else {
        $acces = Jeton (Import-Clixml -Path $fichierCle)
    }

    # liste des HV, une fois, pour vérifier les numéros
    if (-not (Test-Path (Join-Path $cache 'maisons.json'))) {
        try { Set-Content -Path (Join-Path $cache 'maisons.json') -Value (Lire "/ruleset/$ruleset/auctions/" $acces).texte } catch { Write-Host "  liste des HV : $($_.Exception.Message)" }
    }

    # --- le relevé ---
    Write-Host "Lecture de l'HV chez Blizzard..."
    $a = Lire "/ruleset/$ruleset/auctions/$maison" $acces
    $c = Lire "/ruleset/$ruleset/auctions/$maison/commodities" $acces
    $dateReleve = "$($a.date)|$($c.date)"
    $fDate = Join-Path $cache 'releve.date'
    $fAddon = Join-Path $ici 'BlizzardData.lua'
    $dejaVu = (Test-Path $fDate) -and $dateReleve -ne '|' -and [string](Get-Content $fDate -TotalCount 1) -eq $dateReleve
    if ($dejaVu -and (Test-Path $fAddon) -and (Get-Item $fAddon).Length -gt 2000) {
        Write-Host "OK : Blizzard n'a rien publié de neuf depuis le dernier passage." -ForegroundColor Green
        Noter "OK déjà à jour"
        exit 0
    }

    $prix = @{}; $qtes = @{}; $courant = @{}; $echantillon = @{}
    foreach ($source in @(@('a', $a.texte), @('c', $c.texte))) {
        $annonces = @(($source[1] | ConvertFrom-Json).auctions)
        $echantillon[$source[0]] = @($annonces | Select-Object -First 3)
        foreach ($x in $annonces) {
            if (-not $x -or -not $x.item) { continue }
            $q = [long]$x.quantity; if ($q -lt 1) { $q = 1 }
            if ($x.unit_price) { $p = [long]$x.unit_price }
            elseif ($x.buyout) { $p = [long][Math]::Floor([double]$x.buyout / $q) }
            else { continue }          # enchère sans achat immédiat
            $id = [long]$x.item.id
            if (-not $prix.ContainsKey($id)) {
                $prix[$id] = New-Object 'System.Collections.Generic.List[long]'
                $qtes[$id] = New-Object 'System.Collections.Generic.List[long]'
            }
            $prix[$id].Add($p); $qtes[$id].Add($q)
            $courant["$($source[0])$($x.id)"] = "$($source[0])$($x.id);$id;$q;$p;$($x.time_left)"
        }
    }
    if ($prix.Count -eq 0) { throw "Aucune annonce lue (format inattendu ?)" }
    Set-Content -Path (Join-Path $cache 'echantillon.json') -Value ($echantillon | ConvertTo-Json -Depth 8)

    # par objet : moins cher, valeur du marché (moyenne des 15 % d'unités les moins chères), quantité
    $min = @{}; $marche = @{}; $total = @{}
    $pourAddon = New-Object 'System.Collections.Generic.List[string]'
    foreach ($id in $prix.Keys) {
        $p = $prix[$id].ToArray(); $q = $qtes[$id].ToArray()
        [Array]::Sort($p, $q)
        $n = 0L; foreach ($v in $q) { $n += $v }
        $reste = [long][Math]::Max(1, [Math]::Ceiling($n * 0.15))
        $voulu = $reste; $somme = 0.0
        for ($i = 0; $i -lt $p.Length -and $reste -gt 0; $i++) {
            $pris = [Math]::Min($q[$i], $reste)
            $somme += [double]$p[$i] * $pris
            $reste -= $pris
        }
        $min[$id] = $p[0]; $marche[$id] = [long][Math]::Round($somme / $voulu); $total[$id] = $n
        # échelle des 20 premiers prix « prix,quantité », comme un scan en jeu
        $echelle = New-Object System.Text.StringBuilder
        $i = 0; $niveaux = 0
        while ($i -lt $p.Length -and $niveaux -lt 20) {
            $px = $p[$i]; $qx = 0L
            while ($i -lt $p.Length -and $p[$i] -eq $px) { $qx += $q[$i]; $i++ }
            if ($niveaux) { [void]$echelle.Append(',') }
            [void]$echelle.Append("$px,$qx"); $niveaux++
        }
        $pourAddon.Add("[$id]=`"$($p[0])|$n|$echelle`",")
    }

    # --- ventes sûres depuis le relevé précédent, cumulées sur 7 jours ---
    # (une erreur ici ne doit jamais empêcher d'écrire les prix)
    $vendus = @{}; $blocVentes = @(); $fVentesJour = $null; $lignesVentes = $null
    $paliers = @{}
    $fPrec = Join-Path $cache 'precedent.csv'
    try {
        $ventesDir = Join-Path $cache 'ventes'
        New-Item -ItemType Directory -Force -Path $ventesDir | Out-Null
        $heures = 0.0
        if (-not $dejaVu -and (Test-Path $fPrec) -and (Test-Path $fDate)) {
            $d = ([string](Get-Content $fDate -TotalCount 1)).Split('|')
            $ecarts = @{ a = (Heures-Entre $d[0] $a.date); c = (Heures-Entre $d[1] $c.date) }
            $heures = [Math]::Max([double]$ecarts.a, [double]$ecarts.c)
            if ($heures -gt 2.5) { $heures = 0.0 }
            $vendus = Estimer-Ventes ([IO.File]::ReadAllLines($fPrec)) $courant $ecarts $paliers
        }
        $fVentesJour = Join-Path $ventesDir ((Get-Date).ToString('yyyy-MM-dd') + '.csv')
        $depuis = (Get-Date).AddDays(-6).ToString('yyyy-MM-dd')
        $total7 = @{}; $heures7 = 0.0; $duJour = @{}; $heuresJour = 0.0
        $paliers7 = @{}; $paliersJour = @{}
        foreach ($f in @(Get-ChildItem -Path $ventesDir -Filter '*.csv' | Where-Object { $_.BaseName -ge $depuis })) {
            foreach ($ligne in [IO.File]::ReadAllLines($f.FullName)) {
                $z = $ligne.Split(',')
                if ($z[0] -eq 'heures') {
                    $h = [double]::Parse($z[1], $inv); $heures7 += $h
                    if ($f.FullName -eq $fVentesJour) { $heuresJour = $h }
                } elseif ($z[0] -match '^\d+$') {
                    $total7[[long]$z[0]] = [long]$total7[[long]$z[0]] + [long]$z[1]
                    if ($f.FullName -eq $fVentesJour) { $duJour[[long]$z[0]] = [long]$z[1] }
                } elseif ($z[0] -eq 'p') {
                    $pal = "$($z[1]);$($z[2])"
                    $paliers7[$pal] = [long]$paliers7[$pal] + [long]$z[3]
                    if ($f.FullName -eq $fVentesJour) { $paliersJour[$pal] = [long]$z[3] }
                }
            }
        }
        foreach ($id in $vendus.Keys) { $total7[$id] = [long]$total7[$id] + $vendus[$id]; $duJour[$id] = [long]$duJour[$id] + $vendus[$id] }
        $heures7 += $heures; $heuresJour += $heures
        $lignesVentes = New-Object 'System.Collections.Generic.List[string]'
        $lignesVentes.Add('heures,' + $heuresJour.ToString('0.00', $inv))
        foreach ($id in $duJour.Keys) { $lignesVentes.Add("$id,$($duJour[$id])") }
        foreach ($pal in $paliers.Keys) {
            $paliers7[$pal] = [long]$paliers7[$pal] + $paliers[$pal]
            $paliersJour[$pal] = [long]$paliersJour[$pal] + $paliers[$pal]
        }
        foreach ($pal in $paliersJour.Keys) { $lignesVentes.Add("p,$($pal.Replace(';', ',')),$($paliersJour[$pal])") }
        $blocVentes = New-Object 'System.Collections.Generic.List[string]'
        $blocVentes.Add('GetRichBZ.ventes = { heures = ' + $heures7.ToString('0.00', $inv) + ', data = {')
        foreach ($id in $total7.Keys) { $blocVentes.Add("[$id]=$($total7[$id]),") }
        $blocVentes.Add('}, prix = {')
        $parObjet = @{}
        foreach ($pal in $paliers7.Keys) {
            $z = $pal.Split(';'); $id = [long]$z[0]
            if (-not $parObjet.ContainsKey($id)) { $parObjet[$id] = New-Object 'System.Collections.Generic.List[string]' }
            $parObjet[$id].Add("$($z[1]):$($paliers7[$pal])")
        }
        foreach ($id in $parObjet.Keys) { $blocVentes.Add("[$id]=`"$($parObjet[$id] -join ';')`",") }
        $blocVentes.Add('} }')
        Get-ChildItem -Path $ventesDir -Filter '*.csv' | Where-Object { $_.BaseName -lt (Get-Date).AddDays(-30).ToString('yyyy-MM-dd') } | Remove-Item -Force
    } catch {
        Write-Host "  estimation des ventes : $($_.Exception.Message)"
        $vendus = @{}; $blocVentes = @(); $fVentesJour = $null
    }

    # sur le PC : si GitHub a observé plus longtemps (il tourne même PC éteint), on prend ses ventes.
    # Seules des lignes « [objet]=nombre » ou « [objet]="prix:nombre;..." » sont reprises, car l'addon exécute ce fichier.
    if (-not $surGitHub) {
        try {
            $web = (Invoke-WebRequest -Uri $ventesGitHub -UseBasicParsing -TimeoutSec 30).Content
            if ($web -match '(?m)^-- t=(\d+)' -and ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$matches[1]) -lt 10800 -and
                $web -match '(?m)^GetRichBZ\.ventes = \{ heures = (\d+(\.\d+)?), data = \{') {
                $hWeb = [double]::Parse($matches[1], $inv)
                if ($hWeb -gt [double]$heures7) {
                    $repris = New-Object 'System.Collections.Generic.List[string]'
                    $repris.Add('GetRichBZ.ventes = { heures = ' + $hWeb.ToString('0.00', $inv) + ', data = {')
                    foreach ($m in [regex]::Matches($web, '(?m)^\[(\d+)\]=(\d+),\r?$')) { $repris.Add("[$($m.Groups[1].Value)]=$($m.Groups[2].Value),") }
                    $repris.Add('}, prix = {')
                    foreach ($m in [regex]::Matches($web, '(?m)^\[(\d+)\]="(\d+:\d+(;\d+:\d+)*)",\r?$')) { $repris.Add("[$($m.Groups[1].Value)]=`"$($m.Groups[2].Value)`",") }
                    $repris.Add('} }')
                    $blocVentes = $repris
                }
            }
        } catch { Write-Host "  ventes de GitHub indisponibles : $($_.Exception.Message)" }
    }

    # --- pour l'addon : le relevé complet, chargé à la connexion ou au /reload ---
    try { $epoque = [DateTimeOffset]::Parse($a.date, $inv).ToUnixTimeSeconds() } catch { $epoque = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
    $entete = @('-- Écrit par MajBlizzard (API officielle de Blizzard). Ne pas modifier à la main.',
        "GetRichBZ = { time = $epoque, total = $($courant.Count), unique = $($prix.Count), data = {")
    [IO.File]::WriteAllLines("$fAddon.tmp", [string[]](@($entete) + @($pourAddon) + @('} }') + @($blocVentes)))
    Move-Item -Force "$fAddon.tmp" $fAddon
    if ($dejaVu) { Write-Host "OK : prix réécrits pour l'addon." -ForegroundColor Green; Noter "OK prix réécrits pour l'addon"; exit 0 }

    # --- le relevé actuel et le cumul du jour ---
    $lignes = New-Object 'System.Collections.Generic.List[string]'
    $lignes.Add('itemId,min,marche,quantite')
    foreach ($id in $prix.Keys) { $lignes.Add("$id,$($min[$id]),$($marche[$id]),$($total[$id])") }
    [IO.File]::WriteAllLines((Join-Path $cache 'actuel.csv'), $lignes)

    $fJour = Join-Path $jours ((Get-Date).ToString('yyyy-MM-dd') + '.csv')
    $cumul = @{}
    if (Test-Path $fJour) {
        foreach ($ligne in [IO.File]::ReadAllLines($fJour)) {
            $z = $ligne.Split(',')
            if ($z[0] -match '^\d+$') { $cumul[[long]$z[0]] = @([long]$z[1], [long]$z[2], [long]$z[3], [long]$z[4]) }
        }
    }
    $ids = @{}; foreach ($id in $prix.Keys) { $ids[$id] = 1 }; foreach ($id in $vendus.Keys) { $ids[$id] = 1 }
    foreach ($id in $ids.Keys) {
        $j = $cumul[$id]
        if (-not $j) { $j = @(0L, 0L, 0L, 0L); $cumul[$id] = $j }   # moins cher, somme des marchés, relevés, vendus
        if ($prix.ContainsKey($id)) {
            if ($j[0] -eq 0 -or $min[$id] -lt $j[0]) { $j[0] = $min[$id] }
            $j[1] += $marche[$id]; $j[2] += 1
        }
        $j[3] += [long]$vendus[$id]
    }
    $lignes = New-Object 'System.Collections.Generic.List[string]'
    $lignes.Add('itemId,min,sommeMarche,releves,vendus')
    foreach ($id in $cumul.Keys) { $j = $cumul[$id]; $lignes.Add("$id,$($j[0]),$($j[1]),$($j[2]),$($j[3])") }
    [IO.File]::WriteAllLines($fJour, $lignes)

    [IO.File]::WriteAllLines($fPrec, [string[]]@($courant.Values))
    if ($fVentesJour -and $lignesVentes) { [IO.File]::WriteAllLines($fVentesJour, $lignesVentes) }
    Set-Content -Path $fDate -Value $dateReleve
    $limite = (Get-Date).AddDays(-30).ToString('yyyy-MM-dd')
    Get-ChildItem -Path $jours -Filter '*.csv' | Where-Object { $_.BaseName -lt $limite } | Remove-Item -Force

    $bilan = "OK $($prix.Count) objets, $($courant.Count) annonces, publié le $($a.date)"
    Write-Host $bilan -ForegroundColor Green
    Noter $bilan
    exit 0
} catch {
    Write-Host "ECHEC : $($_.Exception.Message)" -ForegroundColor Red
    New-Item -ItemType Directory -Force -Path $cache | Out-Null
    Noter "ECHEC ligne $($_.InvocationInfo.ScriptLineNumber) : $($_.Exception.Message)"
    exit 1
}
