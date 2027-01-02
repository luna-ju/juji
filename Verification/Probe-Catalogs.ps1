param([string]$OutputPath = (Join-Path $PSScriptRoot 'catalog-probes.json'))
$ErrorActionPreference = 'Stop'
$targets = @(
    @{name='Open Library';url='https://openlibrary.org/search.json?q=the%20hobbit&limit=1'},
    @{name='TVmaze';url='https://api.tvmaze.com/search/shows?q=severance'},
    @{name='Google Books';url='https://www.googleapis.com/books/v1/volumes?q=intitle:the%20hobbit&maxResults=1'},
    @{name='Bangumi';url='https://api.bgm.tv/v0/search/subjects?limit=1';body='{"keyword":"三体","filter":{"type":[2]}}'},
    @{name='AniList';url='https://graphql.anilist.co';body='{"query":"query { Page(perPage: 1) { media(search: \"Naruto\", type: ANIME) { id title { romaji } } } }"}'},
    @{name='TMDB';url='https://api.themoviedb.org/3/search/movie?query=alien'},
    @{name='Trakt';url='https://api.trakt.tv/search/movie?query=alien'},
    @{name='MyAnimeList';url='https://api.myanimelist.net/v2/anime?q=naruto&limit=1'},
    @{name='Douban';url='https://api.douban.com/v2/book/search?q=the%20hobbit'}
)
$report = foreach($target in $targets) {
    $started = Get-Date
    try {
        $arguments = @{Uri=$target.url;UseBasicParsing=$true;TimeoutSec=12;Headers=@{'User-Agent'='Juji/0.5.1 (offline development probe)'}}
        if($target.body) { $arguments.Method='POST';$arguments.ContentType='application/json';$arguments.Body=[Text.Encoding]::UTF8.GetBytes($target.body) }
        $response = Invoke-WebRequest @arguments
        [ordered]@{source=$target.name;url=$target.url;time=$started.ToUniversalTime().ToString('o');status=[int]$response.StatusCode;body=$response.Content;error=$null}
    } catch {
        [ordered]@{source=$target.name;url=$target.url;time=$started.ToUniversalTime().ToString('o');status=$null;body=$null;error=$_.Exception.Message}
    }
}
[IO.File]::WriteAllText($OutputPath,($report | ConvertTo-Json -Depth 6),(New-Object Text.UTF8Encoding($false)))
$report | ForEach-Object { Write-Output ($_.source+': '+$(if($_.status){$_.status}else{$_.error})) }
