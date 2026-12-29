%% classifica.m
% Classificatore pale sane / pala danneggiata (revisione del 4/01/2027).
%
%   1. feature di ogni finestra (energie di vibrazione, in scala logaritmica);
%   2. confronto con i voli di riferimento a pale sane della stessa sessione;
%   3. controllo: dalle feature si riconosce la sessione?
%   4. validazione di cinque modelli, lasciando fuori un volo o una sessione;
%   5. dettaglio del modello scelto;
%   6. indicatori e dizionario delle colonne.
%
% Uso: run('src/classifica.m') dalla cartella del progetto, dopo estrai_feature.m.
% Uscite: results/classifica/: tabelle CSV, figure PNG e 0_dizionario_colonne.csv.

%% 0. Impostazioni
clear; clc; close all;

percorso = mfilename('fullpath');
if isempty(percorso)
    cfg.root = pwd;                       % esecuzione per sezioni: cartella corrente = cartella del progetto
else
    cfg.root = fileparts(fileparts(percorso));
end
cfg.ingresso  = fullfile(cfg.root, 'results', 'estrai_feature', '1_feature.csv');
cfg.risultati = fullfile(cfg.root, 'results', 'classifica');
cfg.quota  = 0.5;           % un volo è segnalato se almeno metà delle sue finestre è giudicata danneggiata
cfg.alberi = 100;           % alberi della foresta
cfg.scelto = "logistica 1x";   % modello di cui si danno i dettagli (sezione 5)
if ~isfolder(cfg.risultati), mkdir(cfg.risultati); end
rng(1);                     % la foresta estrae campioni a caso: così il risultato si ripete uguale

%% 1. Feature
% Si usano le 12 energie di vibrazione. Giri e comandi restano fuori: non
% distinguono il danno (sezione 4 di estrai_feature.m).
% Il logaritmo serve perché le energie variano di oltre dieci volte da un volo
% all'altro: in scala logaritmica conta il rapporto tra due valori ("il doppio")
% e non la differenza, e pochi voli molto alti non dominano gli altri.

fprintf('\n=== 1. Feature ===\n');
opts = detectImportOptions(cfg.ingresso);
opts = setvartype(opts, {'finestra', 'volo', 'sessione', 'tipo', 'classe', 'danno', 'motore'}, 'string');
T = readtable(cfg.ingresso, opts);
f1 = ["gyr_" + ["x" "y" "z"], "acc_" + ["x" "y" "z"]] + "_1x";
f2 = replace(f1, "_1x", "_2x");
nomi = [f1 f2];
L = log10(T{:, nomi});

[g, voli] = findgroups(T(:, {'volo', 'sessione', 'tipo', 'danno', 'motore'}));
sano = voli.danno == "0%";
fprintf('Finestre: %d; voli: %d (%d sani, %d danneggiati)\n', height(T), height(voli), nnz(sano), nnz(~sano));

%% 2. Confronto con i voli di riferimento
% Dopo il 27/05 il drone vibra molto di più anche a pale sane. Un modello che
% guarda il valore assoluto delle vibrazioni impara quindi a riconoscere la
% giornata. Per evitarlo si misura quanto un volo si discosta dalla condizione
% nominale di quella giornata: a ogni feature si toglie la media dei voli sani
% della stessa sessione (in scala logaritmica: "quante volte più del normale").
% In pratica vuol dire fare qualche volo a pale sane all'inizio di ogni giornata.
%
% Un volo sano non entra mai nel proprio riferimento, altrimenti sembrerebbe più
% normale di quello che è. Il 05/06 ha un solo volo sano: resta come riferimento
% per gli altri, ma non può essere giudicato, e si toglie dalle prove.

fprintf('\n=== 2. Voli di riferimento ===\n');
med = splitapply(@(x) median(x, 1), L, g);
nV = height(voli);
rif = NaN(nV, numel(nomi));
for v = 1:nV
    r = sano & voli.sessione == voli.sessione(v) & (1:nV)' ~= v;
    if any(r)
        rif(v, :) = mean(med(r, :), 1);
    end
end
esclusi = isnan(rif(:, 1));
fprintf('Voli senza riferimento, esclusi: %s\n', strjoin(voli.volo(esclusi)', ", "));
tieni = ~esclusi(g);
R = L - rif(g, :);
T = T(tieni, :);
L = L(tieni, :);
R = R(tieni, :);
[g, voli] = findgroups(T(:, {'volo', 'sessione', 'tipo', 'danno', 'motore'}));
sano = voli.danno == "0%";
y = T.classe == "danneggiata";
disp(groupcounts(voli, {'sessione', 'danno'}));

%% 3. Dalle feature si riconosce la sessione?
% Si prova a indovinare la sessione dei soli voli sani: tra loro il danno non
% c'è, quindi se ci si riesce le feature contengono l'impronta della giornata.
% Il modello è un'analisi discriminante lineare (LDA): separa i gruppi con dei
% piani. Togliere il riferimento centra i voli sani di ogni sessione, quindi un
% calo è atteso: la prova che conta è lasciare fuori una sessione (sezione 4).

fprintf('\n=== 3. La sessione si riconosce dalle feature? ===\n');
k1 = ismember(nomi, f1);
s = ~y;
riconosciuti = [riconosciSessione(L(s, k1), T.sessione(s), T.volo(s)), ...
                riconosciSessione(R(s, k1), T.sessione(s), T.volo(s))];
casuale = 1 / numel(unique(T.sessione(s)));
fprintf('Voli sani assegnati alla sessione giusta: %.0f%% senza riferimento, %.0f%% con riferimento (a caso: %.0f%%)\n', ...
    100 * riconosciuti, 100 * casuale);

%% 4. Validazione
% Due prove, sempre su voli che il modello non ha mai visto:
%   - un volo fuori: si addestra su tutti gli altri voli e si giudica quello
%     escluso. Nell'addestramento restano però voli della stessa giornata;
%   - una sessione fuori: si esclude una giornata intera. È la prova più severa
%     e la più vicina all'uso vero, cioè giudicare un volo in un giorno nuovo.
% Ogni prova si fa con e senza riferimento, per misurarne l'effetto.
%
% Modelli, dal più semplice:
%   - soglia: una sola feature, acc_z_1x, confrontata con un limite;
%   - logistica: somma pesata delle feature, trasformata in una probabilità;
%   - SVM: cerca il confine, anche curvo, più lontano possibile dalle due classi;
%   - foresta: voto di molti alberi di decisione, ognuno su dati un po' diversi.
% I parametri dei modelli sono fissati in partenza e non si regolano sui
% risultati. Media e scarto per standardizzare le feature si calcolano solo sui
% voli di addestramento. Ogni volo pesa uguale, qualunque sia il numero delle sue
% finestre, e le due classi pesano uguale, anche se i voli sani sono di meno.

fprintf('\n=== 4. Validazione ===\n');
logistica = @(X, y, w) fitclinear(X, y, 'Learner', 'logistic', 'Regularization', 'ridge', ...
    'Lambda', 1 / numel(y), 'Solver', 'lbfgs', 'Weights', w);
svm = @(X, y, w) fitcsvm(X, y, 'KernelFunction', 'gaussian', 'KernelScale', sqrt(size(X, 2)), ...
    'BoxConstraint', 1, 'Weights', w);
foresta = @(X, y, w) fitcensemble(X, y, 'Method', 'Bag', 'NumLearningCycles', cfg.alberi, 'Weights', w, ...
    'Learners', templateTree('MinLeafSize', 5, 'NumVariablesToSample', round(sqrt(size(X, 2))), 'Reproducible', true));
modelli = {
    "soglia acc_z_1x",  "acc_z_1x", logistica      % con una feature la logistica è una soglia
    "logistica 1x",     f1,         logistica
    "logistica 1x+2x",  nomi,       logistica
    "SVM 1x",           f1,         svm
    "foresta 1x",       f1,         foresta};
prove = {"un volo fuori", T.volo; "una sessione fuori", T.sessione};
dati = {"senza", L; "con", R};

righe = cell(0, 1);
dettagli = cell(0, 1);
for p = 1:size(prove, 1)
    for d = 1:size(dati, 1)
        for m = 1:size(modelli, 1)
            X = dati{d, 2}(:, ismember(nomi, modelli{m, 2}));
            danneggiata = convalida(X, y, T.volo, prove{p, 2}, modelli{m, 3});
            quota = splitapply(@mean, double(danneggiata), g);
            allarme = quota >= cfg.quota;
            [~, ~, ~, auc] = perfcurve(~sano, quota, true);
            sens = mean(allarme(~sano));
            falsi = mean(allarme(sano));
            chi = table(prove{p, 1}, dati{d, 1}, modelli{m, 1}, 'VariableNames', {'prova', 'riferimento', 'modello'});
            righe{end + 1, 1} = [chi, table(100 * sens, 100 * falsi, 100 * (sens + 1 - falsi) / 2, auc, ...
                100 * mean(allarme(voli.danno == "5%")), 100 * mean(allarme(voli.danno == "10%")), ...
                'VariableNames', {'sensibilita', 'falsi_allarmi', 'accuratezza_bil', 'auc', 'rilevati_5', 'rilevati_10'})]; %#ok<SAGROW>
            dettagli{end + 1, 1} = [chi(ones(height(voli), 1), :), voli, table(quota, allarme)]; %#ok<SAGROW>
        end
        fprintf('%s, %s riferimento: fatto\n', prove{p, 1}, dati{d, 1});
    end
end
risultati = vertcat(righe{:});
dettagli = vertcat(dettagli{:});
disp(risultati);
writetable(risultati, fullfile(cfg.risultati, '4_risultati.csv'));
writetable(dettagli, fullfile(cfg.risultati, '4_voli.csv'));

fig = nuovaFigura(1200, 480);
tl = tiledlayout(fig, 1, 2, 'TileSpacing', 'compact');
nomiModelli = string(modelli(:, 1));
for p = 1:size(prove, 1)
    ax = nexttile(tl);
    q = risultati(risultati.prova == prove{p, 1}, :);
    B = [q.accuratezza_bil(q.riferimento == "senza"), q.accuratezza_bil(q.riferimento == "con")];
    bar(ax, categorical(nomiModelli, nomiModelli), B);
    yline(ax, 50, ':', 'a caso', 'LineWidth', 1.2, 'HandleVisibility', 'off');
    ylim(ax, [0 100]); grid(ax, 'on');
    ax.TickLabelInterpreter = 'none';     % altrimenti "_" diventa un pedice
    ylabel(ax, 'accuratezza bilanciata per volo [%]');
    title(ax, prove{p, 1});
    legend(ax, {'senza riferimento', 'con riferimento'}, 'Location', 'southwest');
end
salvaFigura(fig, cfg, '4_confronto_modelli');

%% 5. Il modello scelto
% La logistica con le sei energie 1x: ha pochi parametri, si può spiegare (ogni
% feature ha un peso) e usa solo la frequenza a cui, per la fisica, agisce lo
% sbilanciamento. Il dettaglio è sulla prova più severa: una sessione fuori.

fprintf('\n=== 5. Modello scelto: %s ===\n', cfg.scelto);
D = dettagli(dettagli.prova == "una sessione fuori" & dettagli.modello == cfg.scelto, :);
C = D(D.riferimento == "con", :);
C.allarme = double(C.allarme);
gruppi = {"sani segnalati per errore", C.danno == "0%"; "5% rilevati", C.danno == "5%"; "10% rilevati", C.danno == "10%"};
conteggi = table('Size', [3 5], 'VariableTypes', {'string', 'double', 'double', 'double', 'double'}, ...
    'VariableNames', {'gruppo', 'segnalati', 'voli', 'min95', 'max95'});
for k = 1:3
    n = nnz(gruppi{k, 2});
    s = nnz(C.allarme(gruppi{k, 2}));
    [~, ic] = binofit(s, n);               % intervallo di confidenza al 95% di una percentuale
    conteggi(k, :) = {gruppi{k, 1}, s, n, 100 * ic(1), 100 * ic(2)};
end
disp(conteggi);
writetable(conteggi, fullfile(cfg.risultati, '5_conteggi.csv'));

% Dove il danno si vede: per sessione e motore, voli segnalati e spostamento
% medio di ogni feature dal riferimento (log10: 0 = come a pale sane, 0.3 = energia
% doppia). Uno spostamento piccolo vuol dire che con queste feature il danno si
% confonde con la variabilità dei voli sani.
rotti = C.danno ~= "0%";
spostamento = splitapply(@(x) median(x, 1), R(:, k1), g);
[gm, perMotore] = findgroups(C(rotti, {'sessione', 'danno', 'motore'}));
perMotore.voli = accumarray(gm, 1);
perMotore.segnalati = accumarray(gm, C.allarme(rotti));
perMotore = [perMotore, array2table(splitapply(@(x) mean(x, 1), spostamento(rotti, :), gm), 'VariableNames', nomi(k1))];
disp(perMotore);
writetable(perMotore, fullfile(cfg.risultati, '5_per_motore.csv'));

% Volo per volo: quota di finestre giudicate danneggiate
fig = nuovaFigura(1400, 520);
ax = axes(fig); hold(ax, 'on'); grid(ax, 'on');
livelli = {"0%", 'pale sane', [0 0.45 0.74]; "5%", 'pala al 5%', [0.93 0.69 0.13]; "10%", 'pala al 10%', [0.85 0.33 0.10]};
for l = 1:3
    x = find(C.danno == livelli{l, 1});
    stem(ax, x, 100 * C.quota(x), 'filled', 'Color', livelli{l, 3}, 'DisplayName', livelli{l, 2});
end
yl = yline(ax, 100 * cfg.quota, '--', 'LineWidth', 1.2);
yl.DisplayName = 'soglia di allarme';
xline(ax, find(C.sessione(1:end - 1) ~= C.sessione(2:end)) + 0.5, ':', 'HandleVisibility', 'off');
text(ax, find(rotti), 100 * C.quota(rotti) + 3, C.motore(rotti), 'HorizontalAlignment', 'center', 'FontSize', 7);
xlim(ax, [0 height(C) + 1]); ylim(ax, [0 108]);
xlabel(ax, "voli in ordine di tempo; linee tratteggiate: cambio di sessione (" + strjoin(unique(C.sessione, 'stable')', ", ") + ")");
ylabel(ax, 'finestre giudicate danneggiate [%]');
legend(ax, 'Location', 'eastoutside');
title(ax, "Una sessione fuori, con riferimento: " + cfg.scelto);
salvaFigura(fig, cfg, '5_volo_per_volo');

% Curva ROC per volo: si ottiene cambiando la quota di finestre che fa scattare l'allarme
fig = nuovaFigura(560, 520);
ax = axes(fig); hold(ax, 'on'); grid(ax, 'on');
for c = ["senza" "con"]
    q = D(D.riferimento == c, :);
    [fx, fy, ~, auc] = perfcurve(q.danno ~= "0%", q.quota, true);
    plot(ax, 100 * fx, 100 * fy, 'LineWidth', 1.5, 'DisplayName', sprintf('%s riferimento (AUC %.2f)', c, auc));
end
plot(ax, [0 100], [0 100], 'k:', 'DisplayName', 'a caso (AUC 0.50)');
axis(ax, 'square');
xlabel(ax, 'voli sani segnalati per errore [%]'); ylabel(ax, 'voli danneggiati rilevati [%]');
legend(ax, 'Location', 'southeast');
title(ax, "ROC per volo, una sessione fuori: " + cfg.scelto);
salvaFigura(fig, cfg, '5_roc');

% Peso di ogni feature, addestrando su tutti i voli: serve a spiegare il modello,
% non a misurarne le prestazioni. Le feature sono standardizzate, quindi i pesi
% si possono confrontare; feature simili tra loro si dividono il peso.
r = find(nomiModelli == cfg.scelto, 1);
X = R(:, ismember(nomi, modelli{r, 2}));
finale = modelli{r, 3}((X - mean(X, 1)) ./ std(X, 0, 1), y, pesi(T.volo, y));
coefficienti = table(nomi(ismember(nomi, modelli{r, 2}))', finale.Beta, 'VariableNames', {'feature', 'peso'});
disp(coefficienti);
writetable(coefficienti, fullfile(cfg.risultati, '5_pesi.csv'));

%% 6. Indicatori e dizionario delle colonne

ind = {
    'voli',                   height(voli),           'voli', 'voli usati nelle prove'
    'finestre',               height(T),              'finestre', 'finestre usate nelle prove'
    'sessione_senza_rif',     100 * riconosciuti(1),  '%',    'voli sani di cui si indovina la sessione, senza riferimento'
    'sessione_con_rif',       100 * riconosciuti(2),  '%',    'come sopra, con riferimento'
    'sessione_a_caso',        100 * casuale,          '%',    'percentuale attesa tirando a caso'
    };
writetable(cell2table(ind, 'VariableNames', {'indicatore', 'valore', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '6_indicatori.csv'));

dizionario = {
    'prova',             '-', 'un volo fuori o una sessione fuori: che cosa si esclude dall''addestramento'
    'riferimento',       '-', 'con o senza confronto con i voli sani della stessa sessione'
    'modello',           '-', 'modello e feature usate (1x: rotazione, 2x: seconda armonica)'
    'sensibilita',       '%', 'voli danneggiati segnalati'
    'falsi_allarmi',     '%', 'voli sani segnalati per errore'
    'accuratezza_bil',   '%', 'media tra sensibilità e (100 - falsi allarmi): 50 = a caso, anche con classi sbilanciate'
    'auc',               '-', 'area sotto la curva ROC per volo (0.5 = a caso, 1 = perfetto)'
    'rilevati_5, rilevati_10', '%', 'voli al 5% e al 10% segnalati'
    'volo, sessione, tipo, danno, motore', '-', 'come in results/crea_finestre/0_dizionario_colonne.csv'
    'quota',             '-', 'parte delle finestre del volo giudicate danneggiate'
    'allarme',           '-', '1 se quota >= 0.5: il volo è segnalato come danneggiato'
    'segnalati, voli',   'voli', 'voli segnalati e voli del gruppo'
    'gyr_x_1x ... acc_z_1x', 'log10', 'in 5_per_motore: spostamento medio dal riferimento (0 = come a pale sane, 0.3 = energia doppia)'
    'min95, max95',      '%', 'intervallo di confidenza al 95% della percentuale di segnalati (binofit)'
    'peso',              '-', 'coefficiente della feature standardizzata: positivo = spinge verso danneggiata'
    };
writetable(cell2table(dizionario, 'VariableNames', {'colonna', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '0_dizionario_colonne.csv'));
fprintf('\nRisultati in %s\n', cfg.risultati);

%% Funzioni locali

function previsto = convalida(X, y, volo, gruppo, addestra)
% Giudizio su ogni finestra, dato da un modello che non ha visto il suo gruppo
% (il volo o la sessione). Tutto ciò che si impara dai dati, compresa la
% standardizzazione, si calcola solo sulle finestre di addestramento.
previsto = false(size(y));
for q = unique(gruppo)'
    prova = gruppo == q;
    A = X(~prova, :);
    m = mean(A, 1);
    s = std(A, 0, 1);
    modello = addestra((A - m) ./ s, y(~prova), pesi(volo(~prova), y(~prova)));
    previsto(prova) = predict(modello, (X(prova, :) - m) ./ s);
end
end

function w = pesi(volo, y)
% Peso di ogni finestra: 1 / (finestre del suo volo), poi le due classi
% riportate allo stesso peso totale
g = findgroups(volo);
n = accumarray(g, 1);
w = 1 ./ n(g);
w(y) = w(y) / sum(w(y));
w(~y) = w(~y) / sum(w(~y));
end

function quota = riconosciSessione(X, sessione, volo)
% Quota di voli assegnati alla sessione giusta, lasciando fuori un volo per
% volta e decidendo a maggioranza tra le sue finestre
sessione = categorical(sessione);
elenco = unique(volo);
giusti = false(numel(elenco), 1);
for k = 1:numel(elenco)
    prova = volo == elenco(k);
    modello = fitcdiscr(X(~prova, :), sessione(~prova), 'Prior', 'uniform');
    giusti(k) = mode(predict(modello, X(prova, :))) == mode(sessione(prova));
end
quota = mean(giusti);
end

function fig = nuovaFigura(larghezza, altezza)
fig = figure('Position', [100 100 larghezza altezza]);
try
    fig.Theme = 'light';
catch
end
end

function salvaFigura(fig, cfg, nome)
exportgraphics(fig, fullfile(cfg.risultati, string(nome) + ".png"), 'Resolution', 150);
end
