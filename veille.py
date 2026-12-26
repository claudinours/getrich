# Veille « stock qui fond, prix encore calme » : signaux du moment et rejeu des signaux passés.
# Usage : python3 veille.py <dossier blizzard_cache> <fichier de sortie>
# Lit heures/<temps>.csv.gz (objet,moins cher,quantité) et jours/<date>.csv (ventes sûres).
# Écrit veille/<date>.csv (résumé du jour, gardé 60 jours) et la liste en texte.
import gzip, os, sys, glob, datetime as dt
from statistics import median

PRIX_MINI = 10000      # 1 po, en cuivre
STOCK_HABITUEL = 20    # unités
VENTES_JOUR = 5        # ventes sûres par jour
CALME = (0.85, 1.10)   # prix du moment / prix habituel
FOND = 0.40            # stock du moment / stock habituel
JOURS_GARDES = 60
RELEVES_MINI = 6       # relevés pour qu'un jour compte

cache, sortie = sys.argv[1], sys.argv[2]
utc = dt.timezone.utc

def lire_heures():
    releves = []
    for f in glob.glob(os.path.join(cache, 'heures', '*.csv.gz')):
        t = int(os.path.basename(f).split('.')[0])
        d = {}
        with gzip.open(f, 'rt') as g:
            for ligne in g:
                z = ligne.strip().split(',')
                if len(z) == 3:
                    d[int(z[0])] = (int(z[1]), int(z[2]))
        releves.append((t, d))
    return sorted(releves, key=lambda r: r[0])

def resumer(releves):
    """objet -> (prix médian, stock médian) sur une suite de relevés."""
    prix, stock = {}, {}
    for _, d in releves:
        for i, (p, q) in d.items():
            prix.setdefault(i, []).append(p)
            stock.setdefault(i, []).append(q)
    return {i: (median(prix[i]), median(stock[i])) for i in prix}

releves = lire_heures()
dossier = os.path.join(cache, 'veille')
os.makedirs(dossier, exist_ok=True)

par_jour = {}
for t, d in releves:
    par_jour.setdefault(dt.datetime.fromtimestamp(t, utc).date().isoformat(), []).append((t, d))
for jour, liste in par_jour.items():
    fichier = os.path.join(dossier, jour + '.csv')
    deja = 0
    if os.path.exists(fichier):
        with open(fichier) as g:
            deja = int(g.readline().split(',')[1])
    # un jour ancien dont une partie des relevés a été purgée garde son résumé complet
    if len(liste) >= deja:
        with open(fichier, 'w') as g:
            g.write('releves,%d\n' % len(liste))
            for i, (p, q) in resumer(liste).items():
                if p >= PRIX_MINI:
                    g.write('%d,%d,%d\n' % (i, p, q))

if releves:
    dernier = dt.datetime.fromtimestamp(releves[-1][0], utc).date()
    limite = (dernier - dt.timedelta(days=JOURS_GARDES)).isoformat()
    for f in glob.glob(os.path.join(dossier, '*.csv')):
        if os.path.basename(f)[:-4] < limite:
            os.remove(f)

jours = {}   # date -> {objet: (prix, stock)}, seulement les jours assez couverts
for f in glob.glob(os.path.join(dossier, '*.csv')):
    with open(f) as g:
        n = int(g.readline().split(',')[1])
        if n >= RELEVES_MINI:
            jours[dt.date.fromisoformat(os.path.basename(f)[:-4])] = {
                int(z[0]): (int(z[1]), int(z[2])) for z in (l.split(',') for l in g)}

ventes = {}  # date -> {objet: ventes sûres}
for f in glob.glob(os.path.join(cache, 'jours', '*.csv')):
    try:
        jour = dt.date.fromisoformat(os.path.basename(f)[:-4])
    except ValueError:
        continue
    with open(f) as g:
        next(g, None)
        ventes[jour] = {int(z[0]): int(z[4]) for z in (l.strip().split(',') for l in g) if len(z) == 5}
# les fichiers de ventes ne sont gardés que 30 jours : on recopie chaque total dans veille/
for jour, v in ventes.items():
    with open(os.path.join(dossier, jour.isoformat() + '.ventes'), 'w') as g:
        g.writelines('%d,%d\n' % (i, n) for i, n in v.items() if n)
for f in glob.glob(os.path.join(dossier, '*.ventes')):
    jour = dt.date.fromisoformat(os.path.basename(f)[:-7])
    if releves and jour.isoformat() < limite:
        os.remove(f)
    elif jour not in ventes:
        with open(f) as g:
            ventes[jour] = {int(a): int(b) for a, b in (l.split(',') for l in g)}

def habituel(avant):
    """objet -> (prix, stock, ventes par jour) habituels sur les 7 jours qui précèdent `avant`."""
    passes = [j for j in (avant - dt.timedelta(days=k) for k in range(1, 8)) if j in jours]
    if len(passes) < 3:
        return {}
    res = {}
    for i in set().union(*(jours[j] for j in passes)):
        vus = [jours[j][i] for j in passes if i in jours[j]]
        if len(vus) < 3:
            continue
        prix, stock = median(p for p, _ in vus), median(q for _, q in vus)
        vendus = sum(ventes.get(j, {}).get(i, 0) for j in passes) / len(passes)
        if stock >= STOCK_HABITUEL and vendus >= VENTES_JOUR:
            res[i] = (prix, stock, vendus)
    return res

def calmes(maintenant, ref):
    """(objet, fond ?, prix, rapport prix, rapport stock) pour les objets au prix encore normal."""
    for i, (p, q) in maintenant.items():
        if i in ref:
            prix, stock, _ = ref[i]
            if CALME[0] <= p / prix < CALME[1]:
                yield i, q / stock < FOND, p, p / prix, q / stock

L = []
stamp = dt.datetime.fromtimestamp(releves[-1][0], utc).strftime('%Y-%m-%d %H:%M UTC') if releves else '-'
L.append('Veille « stock qui fond, prix encore calme » - relevé du %s' % stamp)
L.append('Jours complets en mémoire : %d (il en faut 3 pour signaler, 6 pour juger)' % len(jours))

ref = habituel(dernier) if releves else {}
signaux = []
if ref:
    signaux = sorted((s for s in calmes(resumer(releves[-6:]), ref) if s[1]), key=lambda s: s[4])
L.append('')
L.append('SIGNAUX DU MOMENT (objet;prix en po;prix habituel en po;stock en %% de l habituel;ventes sûres par jour) : %d' % len(signaux))
for i, _, p, rp, rs in signaux[:30]:
    L.append('%d;%.2f;%.2f;%d;%d' % (i, p / 10000, ref[i][0] / 10000, round(rs * 100), round(ref[i][2])))

# rejeu : chaque jour passé, ce que les signaux ont donné 3 jours plus tard, face aux autres objets calmes
bilan = {True: [0, 0, 0], False: [0, 0, 0]}   # cas, hausses >= 20 %, achats gagnants après 5 % de commission
for jour in sorted(jours):
    apres = jour + dt.timedelta(days=3)
    if apres not in jours or (releves and apres >= dernier):
        continue
    for i, fond, p, _, _ in calmes(jours[jour], habituel(jour)):
        if i in jours[apres]:
            suite = jours[apres][i][0]
            b = bilan[fond]
            b[0] += 1
            b[1] += suite >= p * 1.2
            b[2] += suite * 0.95 > p
L.append('')
L.append('BILAN DES JOURS PASSÉS (3 jours après)')
for fond, nom in ((True, 'stock qui fond'), (False, 'témoin (autres objets au prix calme)')):
    n, haut, gagne = bilan[fond]
    L.append('%s : %d cas, hausse de 20 %% ou plus %s, achat gagnant %s' % (
        nom, n, '%d %%' % round(100 * haut / n) if n else '-', '%d %%' % round(100 * gagne / n) if n else '-'))

with open(sortie, 'w', encoding='utf-8') as g:
    g.write('\n'.join(L) + '\n')
print('\n'.join(L[:2]))
