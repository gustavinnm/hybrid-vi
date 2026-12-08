function Find-DistritoBcpackTable([string] $GameDirectory) {
    foreach ($relative in 'bcpack-tables.bin','data/bcpack-tables.bin') {
        $path = Join-Path $GameDirectory $relative
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
}

function Import-DistritoBcpackTable([string] $Source, [string] $GameDirectory) {
    if ((Get-Item -LiteralPath $Source).Length -ne 77982) {
        throw 'O arquivo selecionado não tem o tamanho esperado da tabela BCPack.'
    }
    $destination = Join-Path $GameDirectory 'bcpack-tables.bin'
    $temp = "$destination.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::Copy($Source, $temp)
        $hash = (Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash
        if ($hash -ne '1F1D4760419202BB5672F0C428CE51E456B5D08FBAEC8F371D043FD94E01C36B') {
            throw 'A tabela selecionada é diferente da versão testada pelo Hybrid VI.'
        }
        [IO.File]::Move($temp, $destination)
    } finally {
        if (Test-Path -LiteralPath $temp -PathType Leaf) { Remove-Item -LiteralPath $temp }
    }
}
