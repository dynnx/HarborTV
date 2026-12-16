import Foundation

/// Leagues added after the first list: further ESPN competitions, and the ones that only have a schedule
/// (a number is TheSportsDB's league id). Same line format as `SportsLeagueCatalogData`. None is followed by default.
enum SportsLeagueCatalogMore {
    static let leagues = """
PWHL|PWHL|PWHL|hockey/pwhl|hockey|https://a.espncdn.com/i/teamlogos/leagues/500/pwhl.png
NATIONS_CHAMP|NATIONS_CHAMP|Rugby Nations Championship|rugby/17567|rugby|
MLR|MLR|Major League Rugby|rugby/289262|rugby|
NPC|NPC|New Zealand NPC|rugby/270563|rugby|
WBC|WBC|World Baseball Classic|baseball/world-baseball-classic|baseball|
CARIBBEAN_SERIES|CARIBBEAN_SERIES|Caribbean Series|baseball/caribbean-series|baseball|
LLWS|LLWS|Little League World Series|baseball/llb|baseball|
NBA_SUMMER|NBA_SUMMER|NBA Summer League|basketball/nba-summer-las-vegas|basketball|https://a.espncdn.com/i/teamlogos/leagues/500/nba.png
KORN_FERRY|KORN_FERRY|Korn Ferry Tour|golf/ntw|golf|
NCAAW_LAX|NCAAW_LAX|NCAA Women's Lacrosse|lacrosse/womens-college-lacrosse|lacrosse|
UWCL|UWCL|UEFA Women's Champions League|soccer/uefa.wchampions|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2408.png
CONCACAF_NL|CONCACAF_NL|Concacaf Nations League|soccer/concacaf.nations.league|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2406.png
CONCACAF_CC|CONCACAF_CC|Concacaf Champions Cup|soccer/concacaf.champions|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2298.png
CONCACAF_W|CONCACAF_W|Concacaf W Championship|soccer/concacaf.womens.championship|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/18969.png
INTERCONTINENTAL|INTERCONTINENTAL|FIFA Intercontinental Cup|soccer/fifa.intercontinental_cup|soccer|
UEFA_SUPER_CUP|UEFA_SUPER_CUP|UEFA Super Cup|soccer/uefa.super_cup|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1272.png
WWCQ_UEFA|WWCQ_UEFA|Women's World Cup Qualifying, Europe|soccer/fifa.wworldq.uefa|soccer|
U17_WORLD_CUP|U17_WORLD_CUP|FIFA Under 17 World Cup|soccer/fifa.world.u17|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2288.png
WOMENS_FA_CUP|WOMENS_FA_CUP|Women's FA Cup|soccer/eng.w.fa|soccer|
WSL_CUP|WSL_CUP|WSL Players Cup|soccer/eng.w.league_cup|soccer|
COMMUNITY_SHIELD|COMMUNITY_SHIELD|Community Shield|soccer/eng.charity|soccer|https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100
EFL_TROPHY|EFL_TROPHY|EFL Trophy|soccer/eng.trophy|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/42.png
SUPERCOPA_ESP|SUPERCOPA_ESP|Spanish Supercopa|soccer/esp.super_cup|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/431.png
COPA_REINA|COPA_REINA|Copa de la Reina|soccer/esp.copa_de_la_reina|soccer|
SUPERCOPPA_ITA|SUPERCOPPA_ITA|Italian Supercoppa|soccer/ita.super_cup|soccer|https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100
DFL_SUPERCUP|DFL_SUPERCUP|German Supercup|soccer/ger.super_cup|soccer|https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100
FRA_WOMEN|FRA_WOMEN|French Première Ligue, Women|soccer/fra.w.1|soccer|
SCOTTISH_CUP|SCOTTISH_CUP|Scottish Cup|soccer/sco.tennents|soccer|https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100
SCOTTISH_CHAMP|SCOTTISH_CHAMP|Scottish Championship|soccer/sco.2|soccer|https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100
ALEAGUE_WOMEN|ALEAGUE_WOMEN|A-League Women|soccer/aus.w.1|soccer|http://a.espncdn.com/i/leaguelogos/soccer/500/2402.png
LIGAMX_WOMEN|LIGAMX_WOMEN|Liga MX Femenil|soccer/mex.w.1|soccer|
COPA_CHILE|COPA_CHILE|Copa Chile|soccer/chi.copa_chi|soccer|http://a.espncdn.com/i/leaguelogos/soccer/500/2331.png
COPA_COLOMBIA|COPA_COLOMBIA|Copa Colombia|soccer/col.copa|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2332.png
INDIA_FL|INDIA_FL|Indian Football League|soccer/ind.2|soccer|https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/default-team-logo-500.png&w=100&h=100
ASEAN_CHAMP|ASEAN_CHAMP|ASEAN Championship|soccer/aff.championship|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2261.png
BOXING|BOXING|Boxing|official-boxing|combat|https://r2.thesportsdb.com/images/media/league/badge/j14hx41784791003.png
ONE|ONE|ONE Championship|official-one|combat|https://cdn.onefc.com/wp-content/uploads/2020/01/ONE_logo-1024-w.png
OKTAGON|OKTAGON|Oktagon MMA|5702|combat|https://r2.thesportsdb.com/images/media/league/badge/4fqdkd1759141220.png
VNL_M|VNL_M|Volleyball Nations League · Men|5083|volleyball|https://r2.thesportsdb.com/images/media/league/badge/vy2eo01625239301.png
VNL_W|VNL_W|Volleyball Nations League · Women|5084|volleyball|https://r2.thesportsdb.com/images/media/league/badge/t36s6v1732874074.png
ITALY_VB|ITALY_VB|Italian SuperLega|4544|volleyball|https://r2.thesportsdb.com/images/media/league/badge/vydgs81785498499.png
ITALY_VBW|ITALY_VBW|Italian Serie A1 · Women|4584|volleyball|https://r2.thesportsdb.com/images/media/league/badge/y0k0rw1555615564.png
PLUSLIGA|PLUSLIGA|Polish PlusLiga|5619|volleyball|https://r2.thesportsdb.com/images/media/league/badge/n0zkno1746542488.png
CEV_CL|CEV_CL|CEV Champions League|5616|volleyball|https://r2.thesportsdb.com/images/media/league/badge/4etf981746458741.png
EHF_CL|EHF_CL|EHF Champions League · Men|4980|handball|https://r2.thesportsdb.com/images/media/league/badge/px6tl61704207123.png
EHF_CLW|EHF_CLW|EHF Champions League · Women|5274|handball|https://r2.thesportsdb.com/images/media/league/badge/i8rtav1650475147.png
HANDBALL_BUNDESLIGA|HANDBALL_BUNDESLIGA|Handball Bundesliga|4533|handball|https://r2.thesportsdb.com/images/media/league/badge/yt21x11783630443.png
ASOBAL|ASOBAL|Liga ASOBAL|4534|handball|https://r2.thesportsdb.com/images/media/league/badge/gktgiq1568314160.png
BWF|BWF|BWF World Tour|5646|badminton|https://r2.thesportsdb.com/images/media/league/badge/d5xvqq1750423289.png
WTT|WTT|World Table Tennis|5641|tabletennis|https://r2.thesportsdb.com/images/media/league/badge/fvesg01750422363.png
WST|WST|World Snooker Tour|4555|snooker|https://r2.thesportsdb.com/images/media/league/badge/0gmkgj1555600537.png
PDC|PDC|PDC Darts|4554|darts|https://r2.thesportsdb.com/images/media/league/badge/isf07m1555602216.png
SUPER_NETBALL|SUPER_NETBALL|Suncorp Super Netball|4540|netball|https://r2.thesportsdb.com/images/media/league/badge/yik0t61557761303.png
ANZ_NETBALL|ANZ_NETBALL|ANZ Premiership|4538|netball|https://r2.thesportsdb.com/images/media/league/badge/7du0cw1555963822.png
NETBALL_SL|NETBALL_SL|Netball Super League|4539|netball|https://r2.thesportsdb.com/images/media/league/badge/8hccap1741344166.png
FIH_PRO|FIH_PRO|FIH Pro League · Men|4558|fieldhockey|https://r2.thesportsdb.com/images/media/league/badge/7f06kq1555843412.png
EHL|EHL|Euro Hockey League|4559|fieldhockey|https://r2.thesportsdb.com/images/media/league/badge/166oni1624293447.png
UCI_WT|UCI_WT|UCI WorldTour|4465|cycling|https://r2.thesportsdb.com/images/media/league/badge/igahc11535183469.png
UCI_WWT|UCI_WWT|UCI Women’s WorldTour|5312|cycling|https://r2.thesportsdb.com/images/media/league/badge/ozlln81659718492.png
UCI_PRO|UCI_PRO|UCI ProSeries|5330|cycling|https://r2.thesportsdb.com/images/media/league/badge/9dyjmo1660817884.png
DIAMOND_LEAGUE|DIAMOND_LEAGUE|Diamond League|5282|athletics|https://r2.thesportsdb.com/images/media/league/badge/7d5xlh1650475438.png
WORLD_ATHLETICS|WORLD_ATHLETICS|World Athletics Championships|5007|athletics|https://r2.thesportsdb.com/images/media/league/badge/b3tgs91749840167.png
WORLD_ATHLETICS_INDOOR|WORLD_ATHLETICS_INDOOR|World Athletics Indoor Championships|5283|athletics|https://r2.thesportsdb.com/images/media/league/badge/1uq5711774008439.png
AHL|AHL|American Hockey League|4738|hockey|https://r2.thesportsdb.com/images/media/league/badge/bm25ej1582197507.png
KHL|KHL|Kontinental Hockey League|4920|hockey|https://r2.thesportsdb.com/images/media/league/badge/tfmf8l1615492008.png
SHL|SHL|Swedish Hockey League|4419|hockey|https://r2.thesportsdb.com/images/media/league/badge/3q8qpc1787927189.png
LIIGA|LIIGA|Finnish Liiga|4931|hockey|https://r2.thesportsdb.com/images/media/league/badge/thj2p31780638296.png
DEL|DEL|Deutsche Eishockey Liga|4925|hockey|https://r2.thesportsdb.com/images/media/league/badge/ttrhds1615493883.png
SDHL|SDHL|Swedish Women's Hockey League|5158|hockey|https://r2.thesportsdb.com/images/media/league/badge/iagjdj1644535046.png
ECHL|ECHL|ECHL|4916|hockey|https://r2.thesportsdb.com/images/media/league/badge/im9a7w1783325344.png
EUROLEAGUE|EUROLEAGUE|EuroLeague|4546|basketball|https://r2.thesportsdb.com/images/media/league/badge/7xjtuy1554397263.png
EUROCUP|EUROCUP|EuroCup Basketball|4547|basketball|https://r2.thesportsdb.com/images/media/league/badge/w54nor1554757326.png
ACB|ACB|Liga ACB|4408|basketball|https://r2.thesportsdb.com/images/media/league/badge/4n3h6z1572778356.png
BASKET_BBL|BASKET_BBL|Basketball Bundesliga|4441|basketball|https://r2.thesportsdb.com/images/media/league/badge/ssgkzq1550038219.png
LNB|LNB|Betclic Elite|4423|basketball|https://r2.thesportsdb.com/images/media/league/badge/60detm1757608684.png
WNBL|WNBL|WNBL|5113|basketball|https://r2.thesportsdb.com/images/media/league/badge/hnate81749406441.png
LF_ENDESA|LF_ENDESA|Liga Femenina Endesa|5486|basketball|https://r2.thesportsdb.com/images/media/league/badge/igl7v11721543579.png
LFB|LFB|La Boulangère Wonderligue|5623|basketball|https://r2.thesportsdb.com/images/media/league/badge/o5r1we1746284587.png
PROD2|PROD2|Pro D2|5172|rugby|https://r2.thesportsdb.com/images/media/league/badge/ng4ixj1645178002.png
RUGBY_CHAMPIONS_CUP|RUGBY_CHAMPIONS_CUP|European Rugby Champions Cup|rugby/271937|rugby|https://r2.thesportsdb.com/images/media/league/badge/kohne11716546580.png
RUGBY_CHALLENGE_CUP|RUGBY_CHALLENGE_CUP|European Rugby Challenge Cup|rugby/272073|rugby|https://r2.thesportsdb.com/images/media/league/badge/ewua6c1716755405.png
BRA_SERIEC|BRA_SERIEC|Brasileirão Série C|4625|soccer|https://r2.thesportsdb.com/images/media/league/badge/3hp64j1778447225.png
BRA_SERIED|BRA_SERIED|Brasileirão Série D|5079|soccer|https://r2.thesportsdb.com/images/media/league/badge/l50edf1778447349.png
BRA_WOMEN|BRA_WOMEN|Brasileirão Feminino|5201|soccer|https://r2.thesportsdb.com/images/media/league/badge/es83901752264616.png
COPA_NORDESTE|COPA_NORDESTE|Copa do Nordeste|5673|soccer|https://r2.thesportsdb.com/images/media/league/badge/fhgtm81754479700.png
COPA_VERDE|COPA_VERDE|Copa Verde|5675|soccer|https://r2.thesportsdb.com/images/media/league/badge/6v5yt71754490790.png
BAIANO|BAIANO|Campeonato Baiano|5684|soccer|https://r2.thesportsdb.com/images/media/league/badge/ehk7hw1756631450.png
EGYPT|EGYPT|Egyptian Premier League|4829|soccer|https://r2.thesportsdb.com/images/media/league/badge/v0iz601786057987.png
MOROCCO|MOROCCO|Botola Pro|4520|soccer|https://r2.thesportsdb.com/images/media/league/badge/bhuork1638558615.png
ALGERIA|ALGERIA|Algerian Ligue 1|4753|soccer|https://r2.thesportsdb.com/images/media/league/badge/ac4ga11714895756.png
TUNISIA|TUNISIA|Tunisian Ligue 1|4828|soccer|https://r2.thesportsdb.com/images/media/league/badge/qz6ueh1778905288.png
UAE|UAE|UAE Pro League|4678|soccer|https://r2.thesportsdb.com/images/media/league/badge/95pes01643234997.png
QATAR|QATAR|Qatar Stars League|4663|soccer|https://r2.thesportsdb.com/images/media/league/badge/hekdan1784606842.png
SAUDI_D1|SAUDI_D1|Saudi First Division|5627|soccer|https://r2.thesportsdb.com/images/media/league/badge/3tsgu31746325240.png
SAUDI_SUPERCUP|SAUDI_SUPERCUP|Saudi Super Cup|5650|soccer|https://r2.thesportsdb.com/images/media/league/badge/i02vsl1754246325.png
IRAQ|IRAQ|Iraq Stars League|5056|soccer|https://r2.thesportsdb.com/images/media/league/badge/qcxorb1724316189.png
JORDAN|JORDAN|Jordanian Pro League|5055|soccer|https://r2.thesportsdb.com/images/media/league/badge/p5gvom1781774834.png
AFLW|AFLW|AFLW|5311|aussie|
"""

    /// The big competitions of sports that have no league in the starter set.
    static let starters = ["VNL_M", "VNL_W", "CEV_CL", "EHF_CL", "EHF_CLW", "BWF", "WTT", "WST", "PDC", "SUPER_NETBALL", "FIH_PRO", "UCI_WT", "DIAMOND_LEAGUE"]
}
