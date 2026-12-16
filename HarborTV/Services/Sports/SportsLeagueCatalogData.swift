import Foundation

/// The ESPN-backed competitions of upstream's sports catalog (src/lib/sports/espn-leagues.ts and the catalogs it merges),
/// one per line: key|tag|name|path|group|logo. Logos are the remote URLs upstream ships; a blank logo means upstream
/// only had a bundled asset or a generic sport icon, and the UI draws a monogram instead.
enum SportsLeagueCatalogData {
    static let groups: [(String, String)] = [("soccer", "Soccer"), ("basketball", "Basketball"), ("football", "Football"), ("baseball", "Baseball"), ("hockey", "Hockey"), ("combat", "Combat"), ("motorsport", "Motorsport"), ("tennis", "Tennis"), ("golf", "Golf"), ("rugby", "Rugby"), ("cricket", "Cricket"), ("aussie", "Aussie Rules"), ("lacrosse", "Lacrosse"), ("volleyball", "Volleyball"), ("handball", "Handball"), ("badminton", "Badminton"), ("tabletennis", "Table tennis"), ("snooker", "Snooker"), ("darts", "Darts"), ("netball", "Netball"), ("fieldhockey", "Field hockey"), ("cycling", "Cycling"), ("winter", "Winter sports"), ("athletics", "Athletics"), ("softball", "Softball"), ("esports", "Esports")]

    static let leagues = """
ROSHN|KSA|Saudi Pro League|soccer/ksa.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2488.png
EPL|EPL|Premier League|soccer/eng.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/23.png
UCL|UCL|Champions League|soccer/uefa.champions|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2.png
LALIGA|ESP|La Liga|soccer/esp.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/15.png
SERIEA|ITA|Serie A|soccer/ita.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/12.png
BUNDESLIGA|GER|Bundesliga|soccer/ger.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/10.png
LIGUE1|FRA|Ligue 1|soccer/fra.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/9.png
MLS|MLS|MLS|soccer/usa.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/19.png
UEL|UEL|Europa League|soccer/uefa.europa|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2310.png
UECLUE|UECL|Conference League|soccer/uefa.europa.conf|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/20296.png
WORLDCUP|WC|World Cup|soccer/fifa.world|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/4.png
ARABIANGCC|AFC|AFC Asian Cup|soccer/afc.asian.cup|soccer|https://r2.thesportsdb.com/images/media/league/badge/0a86rp1710997941.png
NBA|NBA|NBA|basketball/nba|basketball|https://a.espncdn.com/i/teamlogos/leagues/500/nba.png
NCAAB|NCAA|NCAA Basketball|basketball/mens-college-basketball|basketball|
NFL|NFL|NFL|football/nfl|football|https://a.espncdn.com/i/teamlogos/leagues/500/nfl.png
NCAAF|NCAAF|NCAA Football|football/college-football|football|
MLB|MLB|MLB|baseball/mlb|baseball|https://a.espncdn.com/i/teamlogos/leagues/500/mlb.png
NHL|NHL|NHL|hockey/nhl|hockey|https://a.espncdn.com/i/teamlogos/leagues/500/nhl.png
UFC|UFC|UFC / MMA|mma/ufc|combat|https://a.espncdn.com/i/teamlogos/leagues/500/ufc.png
F1|F1|Formula 1|racing/f1|motorsport|https://a.espncdn.com/combiner/i?img=/i/teamlogos/leagues/500/f1.png
NASCAR|NASCAR|NASCAR|racing/nascar-premier|motorsport|
TENNIS|ATP|Tennis (ATP)|tennis/atp|tennis|
TENNIS_WTA|WTA|Tennis (WTA)|tennis/wta|tennis|
PGA|PGA|PGA Tour|golf/pga|golf|
RUGBY|RWC|Rugby World Cup|rugby/164205|rugby|
KINGSCUP|KCUP|Saudi King's Cup|soccer/ksa.kings.cup|soccer|https://r2.thesportsdb.com/images/media/league/badge/bej7om1754244351.png
GULFCUP|GULF|Arabian Gulf Cup|soccer/global.gulf_cup|soccer|
ACLE|ACLE|AFC Champions League Elite|soccer/afc.champions|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2200.png
ACL2|ACL2|AFC Champions League Two|soccer/afc.cup|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2243.png
ACLQ|ACLQ|AFC Champions League Qualifying|soccer/afc.champions_qual|soccer|
CAFCL|CAFCL|CAF Champions League|soccer/caf.champions|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2391.png
CAFCC|CAFCC|CAF Confederation Cup|soccer/caf.confed|soccer|https://r2.thesportsdb.com/images/media/league/badge/faybl51762184629.png
AFCON|AFCON|Africa Cup of Nations|soccer/caf.nations|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/76.png
RSA|RSA|South African Premiership|soccer/rsa.1|soccer|
BRASILEIRAO|BRA|Brasileirao Serie A|soccer/bra.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/85.png
BRASILEIRAOB|BRA2|Brasileirao Serie B|soccer/bra.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2299.png
COPADOBRASIL|CDB|Copa do Brasil|soccer/bra.copa_do_brazil|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/528.png
PAULISTA|PAU|Campeonato Paulista|soccer/bra.camp.paulista|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2322.png
CARIOCA|CAR|Campeonato Carioca|soccer/bra.camp.carioca|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2265.png
MINEIRO|MIN|Campeonato Mineiro|soccer/bra.camp.mineiro|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2360.png
GAUCHO|GAU|Campeonato Gaucho|soccer/bra.camp.gaucho|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2272.png
LIBERTADORES|LIB|Copa Libertadores|soccer/conmebol.libertadores|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/58.png
SUDAMERICANA|SUD|Copa Sudamericana|soccer/conmebol.sudamericana|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1208.png
COPAAMERICA|CAM|Copa America|soccer/conmebol.america|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/83.png
ARG|ARG|Argentine Primera|soccer/arg.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1.png
COPAARG|CARG|Copa Argentina|soccer/arg.copa|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2320.png
URU|URU|Uruguayan Primera|soccer/uru.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1592.png
COL|COL|Colombian Primera A|soccer/col.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1543.png
CHI|CHI|Chilean Primera|soccer/chi.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/86.png
PER|PER|Peruvian Liga 1|soccer/per.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1813.png
PAR|PAR|Paraguayan Primera|soccer/par.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1892.png
ECU|ECU|LigaPro Ecuador|soccer/ecu.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1944.png
VEN|VEN|Venezuelan Primera|soccer/ven.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1947.png
BOL|BOL|Bolivian Primera|soccer/bol.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1949.png
LIGAMX|MEX|Liga MX|soccer/mex.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/22.png
LIGAEXP|MEX2|Liga de Expansion MX|soccer/mex.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2306.png
CCC|CCC|CONCACAF Champions Cup|soccer/concacaf.champions_cup|soccer|
LEAGUESCUP|LGC|Leagues Cup|soccer/concacaf.leagues.cup|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2410.png
GOLDCUP|GOLD|CONCACAF Gold Cup|soccer/concacaf.gold|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/59.png
NWSL|NWSL|NWSL|soccer/usa.nwsl|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2323.png
USOPENCUP|USOC|U.S. Open Cup|soccer/usa.open|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/69.png
USL|USL|USL Championship|soccer/usa.usl.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2292.png
CHAMPIONSHIP|EFLC|EFL Championship|soccer/eng.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/24.png
LEAGUEONE|EFL1|EFL League One|soccer/eng.3|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/25.png
LEAGUETWO|EFL2|EFL League Two|soccer/eng.4|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/26.png
NATIONALLEAGUE|ENL|National League|soccer/eng.5|soccer|
FACUP|FAC|FA Cup|soccer/eng.fa|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/40.png
CARABAO|EFLCUP|Carabao Cup|soccer/eng.league_cup|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/41.png
LALIGA2|ESP2|LaLiga 2|soccer/esp.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/107.png
COPADELREY|CDR|Copa del Rey|soccer/esp.copa_del_rey|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/80.png
SERIEB|ITA2|Serie B|soccer/ita.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/99.png
COPPAITALIA|COPPA|Coppa Italia|soccer/ita.coppa_italia|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2192.png
BUNDESLIGA2|GER2|2. Bundesliga|soccer/ger.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/97.png
DFBPOKAL|DFB|DFB-Pokal|soccer/ger.dfb_pokal|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2061.png
LIGUE2|FRA2|Ligue 2|soccer/fra.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/96.png
COUPEDEFRANCE|CDF|Coupe de France|soccer/fra.coupe_de_france|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/182.png
EREDIVISIE|NED|Eredivisie|soccer/ned.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/11.png
EERSTE|NED2|Eerste Divisie|soccer/ned.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/105.png
KNVB|KNVB|KNVB Beker|soccer/ned.cup|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2196.png
PRIMEIRA|POR|Primeira Liga|soccer/por.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/14.png
TACAPORTUGAL|TACA|Taca de Portugal|soccer/por.taca.portugal|soccer|
SCO|SCO|Scottish Premiership|soccer/sco.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/45.png
TUR|TUR|Turkish Super Lig|soccer/tur.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/18.png
GRE|GRE|Greek Super League|soccer/gre.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/98.png
BEL|BEL|Belgian Pro League|soccer/bel.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/6.png
AUT|AUT|Austrian Bundesliga|soccer/aut.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/5.png
SUI|SUI|Swiss Super League|soccer/sui.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/17.png
SWE|SWE|Allsvenskan|soccer/swe.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/16.png
DEN|DEN|Danish Superliga|soccer/den.1|soccer|
NOR|NOR|Eliteserien|soccer/nor.1|soccer|
RUS|RUS|Russian Premier League|soccer/rus.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/106.png
NATIONSLEAGUE|UNL|UEFA Nations League|soccer/uefa.nations|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2395.png
EURO|EURO|UEFA Euro|soccer/uefa.euro|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/74.png
CLUBWORLDCUP|CWC|FIFA Club World Cup|soccer/fifa.cwc|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1932.png
WCQUEFA|WCQE|World Cup Qualifying: UEFA|soccer/fifa.worldq.uefa|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/67.png
WCQCONMEBOL|WCQS|World Cup Qualifying: CONMEBOL|soccer/fifa.worldq.conmebol|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/65.png
WCQCAF|WCQA|World Cup Qualifying: CAF|soccer/fifa.worldq.caf|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/63.png
WCQAFC|WCQC|World Cup Qualifying: AFC|soccer/fifa.worldq.afc|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/62.png
JLEAGUE|JPN|J1 League|soccer/jpn.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2199.png
CSL|CHN|Chinese Super League|soccer/chn.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2350.png
ISL|IND|Indian Super League|soccer/ind.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2334.png
ALEAGUE|AUS|A-League Men|soccer/aus.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/1308.png
WNBA|WNBA|WNBA|basketball/wnba|basketball|https://a.espncdn.com/i/teamlogos/leagues/500/wnba.png
GLEAGUE|GLG|NBA G League|basketball/nba-development|basketball|https://a.espncdn.com/i/teamlogos/leagues/500/nba_gleague.png
NCAAW|NCAAW|NCAA Women's Basketball|basketball/womens-college-basketball|basketball|
FIBA|FIBA|FIBA World Cup|basketball/fiba|basketball|https://a.espncdn.com/i/teamlogos/leagues/500/fiba.png
NBL|NBL|NBL Australia|basketball/nbl|basketball|https://a.espncdn.com/i/teamlogos/leagues/500/nbl.png
NCAABASE|NCAABSB|NCAA Baseball|baseball/college-baseball|baseball|
NCAAHOCKEY|NCAAH|NCAA Ice Hockey|hockey/mens-college-hockey|hockey|
PFL|PFL|Professional Fighters League|mma/pfl|combat|https://a.espncdn.com/i/teamlogos/leagues/500/pfl.png
BELLATOR|BELL|Bellator MMA|mma/bellator|combat|
INDYCAR|INDY|IndyCar Series|racing/irl|motorsport|https://a.espncdn.com/i/espn/teamlogos/500/indycar_series.png
XFINITY|NXS|NASCAR Xfinity Series|racing/nascar-secondary|motorsport|
TRUCKSERIES|NCTS|NASCAR Truck Series|racing/nascar-truck|motorsport|
LPGA|LPGA|LPGA Tour|golf/lpga|golf|https://a.espncdn.com/i/teamlogos/leagues/500/lpga.png
CHAMPIONSTOUR|PGAC|PGA Tour Champions|golf/champions-tour|golf|https://a.espncdn.com/i/espn/teamlogos/500/pga_champions_tour.png
LIVGOLF|LIV|LIV Golf|golf/liv|golf|https://a.espncdn.com/i/teamlogos/leagues/500/livgolf.png
URC|URC|United Rugby Championship|rugby/270557|rugby|
TOP14|TOP14|French Top 14|rugby/270559|rugby|
SUPERRUGBY|SRP|Super Rugby Pacific|rugby/242041|rugby|
RUGBYTEST|RTEST|Rugby Internationals|rugby/289234|rugby|
IPL|IPL|Indian Premier League|cricket/8048|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/8048.png
BIGBASH|BBL|Big Bash League|cricket/8044|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/8044.png
SA20|SA20|SA20|cricket/21275|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/21275.png
ILT20|ILT20|International League T20|cricket/20921|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/20921.png
MLC|MLC|Major League Cricket|cricket/21266|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/21266.png
WPL|WPL|Women's Premier League|cricket/21282|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/21282.png
HUNDREDW|H100W|The Hundred Women's|cricket/21376|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/21376.png
ASHES|ASHES|The Ashes|cricket/22975|cricket|
WTC|WTC|ICC World Test Championship|cricket/19430|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/19430.png
ICCWC|ICCWC|ICC Cricket World Cup|cricket/8039|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/8039.png
COUNTY|CCH|County Championship|cricket/8052|cricket|
SHEFFIELD|SHFD|Sheffield Shield|cricket/8043|cricket|https://a.espncdn.com/i/leaguelogos/cricket/500/8043.png
RANJI|RANJI|Ranji Trophy|cricket/8050|cricket|
AFL|AFL|AFL|australian-football/afl|aussie|https://a.espncdn.com/i/teamlogos/leagues/500/afl.png
PLL|PLL|Premier Lacrosse League|lacrosse/pll|lacrosse|https://a.espncdn.com/i/teamlogos/leagues/500/pll.png
WSL|WSL|Women's Super League|soccer/eng.w.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2314.png
CLUBFRIENDLY|CLUBFRIENDLY|Club Friendly|soccer/club.friendly|soccer|
INTFRIENDLY|INTFRIENDLY|International Friendly|soccer/fifa.friendly|soccer|
INTFRIENDLYW|INTFRIENDLYW|Women's International Friendly|soccer/fifa.friendly.w|soccer|
SCOTTISHLC|SCOTTISHLC|Scottish League Cup|soccer/sco.cis|soccer|
USLSUPER|USLSUPER|USL Super League|soccer/usa.w.usl.1|soccer|
LIGAF|LIGAF|Liga F|soccer/esp.w.1|soccer|
USLONE|USLONE|USL League One|soccer/usa.usl.l1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2452.png
NSL|NSL|Northern Super League|soccer/can.w.nsl|soccer|
EREDIVISIEW|EREDIVISIEW|Dutch Vrouwen Eredivisie|soccer/ned.w.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2453.png
ARG2|ARG2|Argentine Nacional B|soccer/arg.2|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2294.png
ARG3|ARG3|Argentine Primera B|soccer/arg.3|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2308.png
HON|HON|Honduran Liga Nacional|soccer/hon.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2247.png
CRC|CRC|Costa Rican Primera Division|soccer/crc.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2245.png
GUA|GUA|Guatemalan Liga Nacional|soccer/gua.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2248.png
SLV|SLV|Salvadoran Primera Division|soccer/slv.1|soccer|https://a.espncdn.com/i/leaguelogos/soccer/500/2244.png
NCAAMSOCCER|NCAAMSOCCER|NCAA Men's Football|soccer/usa.ncaa.m.1|soccer|
NCAAWSOCCER|NCAAWSOCCER|NCAA Women's Football|soccer/usa.ncaa.w.1|soccer|
LFA|LFA|Legacy Fighting Alliance|mma/lfa|combat|
NCAAW_VB|NCAAW_VB|NCAA Women's Volleyball|volleyball/womens-college-volleyball|volleyball|https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/sports-volleyball-solid.png
NCAAM_VB|NCAAM_VB|NCAA Men's Volleyball|volleyball/mens-college-volleyball|volleyball|https://a.espncdn.com/combiner/i?img=/redesign/assets/img/icons/sports-volleyball-solid.png
NCAA_FIELDHOCKEY|NCAA_FIELDHOCKEY|NCAA Women's Field Hockey|field-hockey/womens-college-field-hockey|fieldhockey|
NCAA_SOFTBALL|NCAA_SOFTBALL|NCAA Softball|baseball/college-softball|softball|https://a.espncdn.com/i/espn/misc_logos/500/ncaa_womens_softball.png
BRA_SUPERCOPA|BRA_SUPERCOPA|Supercopa Rei|soccer/bra.supercopa_do_brazil|soccer|https://r2.thesportsdb.com/images/media/league/badge/31h8771766587003.png
AFC_WOMEN|AFC_WOMEN|AFC Women's Asian Cup|soccer/afc.w.asian.cup|soccer|https://r2.thesportsdb.com/images/media/league/badge/m0scwf1726416187.png
AFCON_WOMEN|AFCON_WOMEN|Women's Africa Cup of Nations|soccer/caf.w.nations|soccer|https://r2.thesportsdb.com/images/media/league/badge/cv0ii71707321452.png
AFCON_QUAL|AFCON_QUAL|Africa Cup of Nations Qualifying|soccer/caf.nations_qual|soccer|https://r2.thesportsdb.com/images/media/league/badge/e95om51730134202.png
UFL|UFL|UFL|football/ufl|football|https://a.espncdn.com/combiner/i?img=/i/teamlogos/leagues/500/ufl.png
NRL|NRL|NRL|rugby-league/3|rugby|https://a.espncdn.com/i/teamlogos/leagues/500/nrl.png
SIXNATIONS|SIXNATIONS|Six Nations|rugby/180659|rugby|
PREMRUGBY|PREMRUGBY|Premiership Rugby|rugby/267979|rugby|
DPWORLD|DPWORLD|DP World Tour|golf/eur|golf|https://a.espncdn.com/combiner/i?img=/i/espn/teamlogos/500/european_tour.png
NLL|NLL|National Lacrosse League|lacrosse/nll|lacrosse|https://a.espncdn.com/guid/5f77fe12-e54f-41a1-904e-77135452f348/logos/default.png
NCAAM_LAX|NCAAM_LAX|NCAA Men's Lacrosse|lacrosse/mens-college-lacrosse|lacrosse|
NCAAW_HOCKEY|NCAAW_HOCKEY|NCAA Women's Ice Hockey|hockey/womens-college-hockey|hockey|
"""
}
