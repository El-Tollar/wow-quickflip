/* QuickFlip Gold Tracker — Frontend Application */
(() => {
  "use strict";

  const state = {
    data: null,
    lastMtime: 0,
    activeChar: null,
    activeTab: "overview",
    chartMode: "cum",
    wealthMode: "net",
    topFlopScope: "closed",
    perfSubTab: "closed",
    selectedMarketId: null,
    marketHistory: null,
    marketHours: 72,
    profitHoverIdx: null,
    wealthHoverIdx: null,
    marketHoverIdx: null,
  };

  const $ = (id) => document.getElementById(id);

  // -------------------------------------------------------------------------
  // Formatting helpers (WoW Gold / Silver / Copper)
  // -------------------------------------------------------------------------
  function escapeHtml(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function splitCopper(c) {
    const rounded = Math.round(Number(c) || 0);
    const neg = rounded < 0;
    const abs = Math.abs(rounded);
    return {
      neg,
      g: Math.floor(abs / 10000),
      s: Math.floor(abs / 100) % 100,
      k: abs % 100,
    };
  }

  function moneyPlain(c, signed = false) {
    if (c === null || c === undefined) return "—";
    const { neg, g, s, k } = splitCopper(c);
    const prefix = neg ? "-" : signed && (g || s || k) ? "+" : "";
    if (g > 0) return `${prefix}${g.toLocaleString("fr-FR")}g ${String(s).padStart(2, "0")}s`;
    if (s > 0) return `${prefix}${s}s ${String(k).padStart(2, "0")}c`;
    return `${prefix}${k}c`;
  }

  function moneyHtml(c, signed = false) {
    if (c === null || c === undefined) return '<span class="dim-val">—</span>';
    const { neg, g, s, k } = splitCopper(c);
    const prefix = neg ? "-" : signed && (g || s || k) ? "+" : "";
    let inner = "";
    if (g > 0) {
      inner = `${g.toLocaleString("fr-FR")}<span class="gold-coin">g</span> ${String(s).padStart(2, "0")}<span class="silver-coin">s</span>`;
    } else if (s > 0) {
      inner = `${s}<span class="silver-coin">s</span> ${String(k).padStart(2, "0")}<span class="copper-coin">c</span>`;
    } else {
      inner = `${k}<span class="copper-coin">c</span>`;
    }
    if (signed) {
      const cls = neg ? "neg-val" : g === 0 && s === 0 && k === 0 ? "dim-val" : "pos-val";
      return `<span class="${cls}">${prefix}${inner}</span>`;
    }
    return `${prefix}${inner}`;
  }

  function fmtDateTime(ts) {
    if (!ts) return "—";
    const d = new Date(ts * 1000);
    return d.toLocaleString("fr-FR", {
      day: "2-digit",
      month: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    });
  }

  function fmtRelativeFromNow(mtimeSec) {
    if (!mtimeSec) return "inconnu";
    const diff = Math.max(0, Math.floor(Date.now() / 1000 - mtimeSec));
    if (diff < 60) return `il y a ${diff}s`;
    if (diff < 3600) return `il y a ${Math.floor(diff / 60)} min`;
    const h = Math.floor(diff / 3600);
    const m = Math.floor((diff % 3600) / 60);
    return `il y a ${h}h${String(m).padStart(2, "0")}`;
  }

  function stratTag(kind) {
    const k = String(kind || "range").toLowerCase();
    return `<span class="tag tag-${escapeHtml(k)}">${escapeHtml(k)}</span>`;
  }

  function tierBadgeHtml(tier, sizeMultPct, coolHours, extraMarginPct, compact = false) {
    const t = String(tier || "probe").toLowerCase();
    const labels = {
      boost: `BOOST ${sizeMultPct}%`,
      cruise: compact ? "CROISIÈRE" : `CROISIÈRE ${sizeMultPct}%`,
      probe: `SONDE ${sizeMultPct}%`,
      cautious: compact && extraMarginPct > 0 ? `PRUDENT +${extraMarginPct}%` : `PRUDENT ${sizeMultPct}%`,
      cooldown: `PAUSE ${coolHours ?? 18}h`,
      banned: "BANNI",
    };
    return `<span class="tier-pill tier-${escapeHtml(t)}">${escapeHtml(labels[t] || t.toUpperCase())}</span>`;
  }

  function itemCellHtml(name, id) {
    const safe = escapeHtml(name || (id ? `Objet #${id}` : "?"));
    if (id) {
      return `<a class="item-link" data-jump-item="${id}" title="Voir la courbe de prix HV sur 7 jours">${safe}</a>`;
    }
    return `<span>${safe}</span>`;
  }

  function showToast(msg) {
    const el = $("toast");
    el.textContent = msg;
    el.hidden = false;
    clearTimeout(showToast._t);
    showToast._t = setTimeout(() => {
      el.hidden = true;
    }, 3200);
  }

  // -------------------------------------------------------------------------
  // Data fetching & Auto-sync
  // -------------------------------------------------------------------------
  async function loadData(isAutoUpdate = false) {
    try {
      const qs = state.activeChar ? `?char=${encodeURIComponent(state.activeChar)}` : "";
      const res = await fetch(`/api/data${qs}`);
      const json = await res.json();
      if (!json.ok) {
        $("errorBanner").textContent = json.error || "Erreur lors de la lecture de QuickFlip.lua";
        $("errorBanner").hidden = false;
        $("syncDot").className = "sync-dot err";
        $("syncText").textContent = "Fichier introuvable";
        return;
      }
      $("errorBanner").hidden = true;
      state.data = json;
      state.lastMtime = json.file.mtime;
      state.activeChar = json.activeChar;

      renderAll();
      if (isAutoUpdate) {
        showToast("Données mises à jour depuis WoW (/reload détecté) !");
      }
    } catch (err) {
      $("errorBanner").textContent = `Impossible de joindre le serveur local : ${err.message}`;
      $("errorBanner").hidden = false;
      $("syncDot").className = "sync-dot err";
      $("syncText").textContent = "Serveur hors ligne";
    }
  }

  async function pollStatus() {
    try {
      const res = await fetch("/api/status");
      const st = await res.json();
      if (st.ok) {
        $("syncDot").className = "sync-dot";
        $("syncText").textContent = `Auto-sync · Sauvegarde ${fmtRelativeFromNow(st.mtime)}`;
        if (state.lastMtime && st.mtime !== state.lastMtime) {
          await loadData(true);
          if (state.selectedMarketId) {
            await loadMarketItem(state.selectedMarketId);
          }
        }
      }
    } catch (_) {
      $("syncDot").className = "sync-dot warn";
      $("syncText").textContent = "En attente du serveur…";
    }
  }

  // -------------------------------------------------------------------------
  // Rendering: Header & KPIs
  // -------------------------------------------------------------------------
  function renderHeader() {
    const d = state.data;
    const charDisplay = d.activeChar.replace(/-$/, "");
    const modeNames = { 1: "Playing (2h)", 2: "Sleeping (8h)", 3: "Leaving (24h)" };
    const modeLabel = modeNames[d.settings?.mode || 1] || "2h";
    $("charSubtitle").textContent = `${charDisplay} (${d.activeFaction}) · Mode ${modeLabel} · Compte ${d.file.account}`;

    $("openCountBadge").textContent = d.kpis.openPositionsCount;
    $("closedCountBadge").textContent = d.kpis.closedCount;
    $("marketCountBadge").textContent = d.kpis.trackedMarketItems;

    const wrap = $("charPickerWrap");
    const sel = $("charSelect");
    if (d.characters.length > 1) {
      wrap.hidden = false;
      sel.innerHTML = d.characters
        .map((c) => `<option value="${escapeHtml(c)}" ${c === d.activeChar ? "selected" : ""}>${escapeHtml(c.replace(/-$/, ""))}</option>`)
        .join("");
    } else {
      wrap.hidden = true;
    }

    $("syncDot").className = "sync-dot";
    $("syncText").textContent = `Auto-sync · Sauvegarde ${fmtRelativeFromNow(d.file.mtime)}`;
  }

  function renderKPIs() {
    const k = state.data.kpis;
    const bestStrat = state.data.strategies.find((s) => s.flips > 0);
    const bestStratText = bestStrat
      ? `${bestStrat.kind.toUpperCase()} (${moneyPlain(bestStrat.profit, true)})`
      : "—";
    const bestStratSub = bestStrat && bestStrat.roiPct !== null
      ? `ROI ${bestStrat.roiPct}% · ${bestStrat.winRatePct}% gagnants`
      : "Pas encore de flip terminé";

    const cards = [
      {
        cls: k.totalProfit >= 0 ? "pos" : "neg",
        label: "Profit Net Réalisé",
        value: moneyHtml(k.totalProfit, true),
        sub: `Aujourd'hui : ${moneyHtml(k.todayProfit, true)} · 7j : ${moneyHtml(k.weekProfit, true)}`,
      },
      {
        cls: "pos",
        label: "Flips Clôturés",
        value: k.closedWinRatePct !== null ? `${k.closedWinRatePct}%` : "—",
        sub: `${k.closedCount} finis · ROI moyen ${k.closedRoiPct ?? 0}% · Médiane ${k.medianSaleHours ?? "—"}h`,
      },
      {
        cls: "info",
        label: "Stock (Valeur Réaliste)",
        value: moneyHtml(k.realisticStockValue),
        sub: `Payé ${moneyPlain(k.openStockCost)} (${k.openPositionsCount} lots) · Latent réaliste : ${moneyHtml(k.realisticLatentProfit, true)}`,
      },
      {
        cls: k.realisticNetGain >= 0 ? "pos" : "neg",
        label: "Bilan Net Réel (Tout inclus)",
        value: moneyHtml(k.realisticNetGain, true),
        sub: `Braderie : ${moneyHtml(k.totalProfit + k.marketLatentProfit, true)} · Cible : ${moneyHtml(k.totalProfit + k.projectedProfit, true)}`,
      },
      {
        cls: "purple",
        label: "Locomotive Actuelle",
        value: escapeHtml(bestStratText),
        sub: escapeHtml(bestStratSub),
      },
    ];

    $("kpiGrid").innerHTML = cards
      .map(
        (c) => `
      <div class="kpi-card ${c.cls}">
        <div class="kpi-label">${c.label}</div>
        <div class="kpi-value">${c.value}</div>
        <div class="kpi-sub">${c.sub}</div>
      </div>`
      )
      .join("");
  }

  // -------------------------------------------------------------------------
  // Gold Optimization Insights (tailored to real data)
  // -------------------------------------------------------------------------
  function renderInsights() {
    const d = state.data;
    const insights = [];

    // 1. Compare strategies efficiency (ROI & Gold/hour & Expiry rate)
    const activeStrats = d.strategies.filter((s) => s.flips >= 2);
    if (activeStrats.length >= 1) {
      const byHour = [...activeStrats]
        .filter((s) => s.profitPerActiveHour !== null)
        .sort((a, b) => b.profitPerActiveHour - a.profitPerActiveHour);
      if (byHour.length > 0) {
        const top = byHour[0];
        insights.push({
          tone: "good",
          title: `Meilleur rendement horaire : ${top.kind.toUpperCase()}`,
          body: `Génère ${moneyPlain(top.profitPerActiveHour, true)} par heure de mise en vente (ROI ${top.roiPct}%, médiane ${top.medianHours}h sur ${top.flips} flips).`,
        });
      }

      const highExp = activeStrats.find((s) => s.posts >= 5 && s.expiryRatePct >= 40);
      if (highExp) {
        insights.push({
          tone: "warn",
          title: `Expirations élevées en ${highExp.kind.toUpperCase()} (${highExp.expiryRatePct}%)`,
          body: `${highExp.expired} expirations sur ${highExp.posts} mises en vente (${moneyPlain(highExp.deposits)} de dépôts perdus). Passer en mode Sleeping (8h) au lieu de 2h réduit souvent la casse de dépôts sur ces lots.`,
        });
      }
    }

    // 2. Check open positions undercut / market drop vs ready to sell
    const underwater = d.openPositions.filter(
      (p) => p.marketPrice && p.marketPrice < p.unitCost * 0.85
    );
    if (underwater.length > 0) {
      const worst = underwater[0];
      insights.push({
        tone: "warn",
        title: `${underwater.length} position(s) sous pression à l'HV`,
        body: `Ex: ${worst.name} (payé ${moneyPlain(worst.unitCost)}/u, min HV actuel ${moneyPlain(worst.marketPrice)}/u). Évite de brader si c'est un petit lot isolé ; vérifie sa courbe HV en cliquant dessus.`,
      });
    }

    const aboveTarget = d.openPositions.filter(
      (p) => p.marketPrice && p.marketPrice >= p.targetPrice
    );
    if (aboveTarget.length > 0) {
      insights.push({
        tone: "good",
        title: `${aboveTarget.length} stock(s) avec un HV au-dessus de ta cible !`,
        body: `Ex: ${aboveTarget.slice(0, 2).map((p) => p.name).join(", ")}. S'ils sont dans tes sacs ou ta boîte aux lettres, poste-les vite pour encaisser au prix fort.`,
      });
    }

    // 3. Vendor deals missed opportunity
    if (d.kpis.vendorDealsSeen > 10 && d.kpis.vendorDealsMade === 0) {
      insights.push({
        tone: "good",
        title: `${d.kpis.vendorDealsSeen} deals VENDOR repérés (${moneyPlain(d.kpis.vendorDealsPotential)} gratuits)`,
        body: `Ce sont des objets listés sous le prix de rachat PNJ : 0 risque, or immédiat. Traite toujours les lignes bleues VENDOR en premier dans Missions.`,
      });
    }

    // 4. Signal Hold check
    const heldSig = d.signals.find((s) => s.kind === "held" && s.resolved >= 5);
    const buySig = d.signals.find((s) => s.kind === "buy" && s.resolved >= 5);
    if (heldSig && buySig && heldSig.hitRatePct !== null && buySig.hitRatePct !== null) {
      const diff = buySig.hitRatePct - heldSig.hitRatePct;
      insights.push({
        tone: diff >= 0 ? "good" : "warn",
        title: `Filtre de prudence (Hold) : ${heldSig.hitRatePct}% vs ${buySig.hitRatePct}%`,
        body:
          diff >= 5
            ? `Les signaux bloqués par Hold remontent moins souvent (${heldSig.hitRatePct}%) que les signaux validés (${buySig.hitRatePct}%) : le filtre te protège bien.`
            : `Les signaux bloqués par Hold sont quand même remontés dans ${heldSig.hitRatePct}% des cas : tes seuils de blocage sont peut-être un peu stricts.`,
      });
    }

    $("insightsList").innerHTML = insights
      .slice(0, 4)
      .map(
        (it) => `
      <div class="insight-item ${it.tone}">
        <div class="insight-title">${escapeHtml(it.title)}</div>
        <div class="insight-body">${escapeHtml(it.body)}</div>
      </div>`
      )
      .join("");
  }

  // -------------------------------------------------------------------------
  // Tables: Strategies, Top/Flop, Portfolio, Closed, Records, Ledger
  // -------------------------------------------------------------------------
  function renderStrategies() {
    const tbody = $("strategyTable").querySelector("tbody");
    tbody.innerHTML = state.data.strategies
      .map((s) => {
        const winTxt = s.winRatePct !== null ? `${s.winRatePct}% <span class="dim-val">(${s.won}/${s.flips})</span>` : "—";
        const roiCls = (s.roiPct ?? 0) >= 0 ? "pos-val" : "neg-val";
        const expCls = s.expiryRatePct >= 40 ? "neg-val" : "dim-val";
        return `
        <tr>
          <td>${stratTag(s.kind)}</td>
          <td class="num">${s.flips}</td>
          <td class="num">${winTxt}</td>
          <td class="num">${moneyHtml(s.cost)}</td>
          <td class="num">${moneyHtml(s.profit, true)}</td>
          <td class="num ${roiCls}">${s.roiPct !== null ? `${s.roiPct > 0 ? "+" : ""}${s.roiPct}%` : "—"}</td>
          <td class="num">${s.profitPerActiveHour !== null ? moneyHtml(s.profitPerActiveHour, true) : "—"}</td>
          <td class="num ${expCls}">${s.expired}/${s.posts} (${s.expiryRatePct}%)</td>
          <td class="num">${s.medianHours !== null ? `${s.medianHours}h` : "—"}</td>
          <td class="num">${s.openCount > 0 ? `${s.openCount} (${moneyPlain(s.openCost)})` : '<span class="dim-val">0</span>'}</td>
        </tr>`;
      })
      .join("");
  }

  function renderTopFlop() {
    const goods = state.data.goodsRanking;
    const closedOnly = state.topFlopScope === "closed";

    let source = closedOnly
      ? goods
          .filter((g) => g.closedFlips > 0 || g.unitsSold > 0)
          .map((g) => ({
            ...g,
            metricProfit: g.closedFlips > 0 && !g.isOpen ? g.closedProfit : g.grossSaleProfit - (g.isOpen ? 0 : g.depositsPaid),
            metricRoi: g.closedRoiPct ?? g.roiPct,
          }))
      : goods.map((g) => ({ ...g, metricProfit: g.netProfit, metricRoi: g.roiPct }));

    const sortedDesc = [...source].sort((a, b) => b.metricProfit - a.metricProfit);
    const top = sortedDesc.filter((g) => g.metricProfit > 0).slice(0, 8);

    $("topGoodsTable").querySelector("tbody").innerHTML =
      top
        .map(
          (g) => `
      <tr>
        <td>${itemCellHtml(g.name, g.id)} ${g.isOpen ? '<span class="badge" title="Position encore ouverte">actif</span>' : ""}</td>
        <td class="num">${g.closedFlips || g.salesCount} <span class="dim-val">(${g.unitsSold} u)</span></td>
        <td class="num pos-val">${g.metricRoi !== null ? `+${g.metricRoi}%` : "—"}</td>
        <td class="num">${moneyHtml(g.metricProfit, true)}</td>
      </tr>`
        )
        .join("") || '<tr><td colspan="4" class="dim-val">Aucune vente finalisée pour le moment.</td></tr>';

    // Flops: show worst realized OR items eating the most deposits/expirations
    const flopPool = closedOnly
      ? [...goods]
          .filter((g) => g.closedFlips > 0 || g.closedExpired > 0)
          .sort((a, b) => (a.closedProfit - b.closedProfit) || (b.closedExpired - a.closedExpired))
      : [...goods].sort((a, b) => a.netProfit - b.netProfit);

    $("flopGoodsTable").querySelector("tbody").innerHTML =
      flopPool
        .slice(0, 8)
        .map((g) => {
          const val = closedOnly ? g.closedProfit : g.netProfit;
          const tBadge = tierBadgeHtml(g.tier, g.sizeMultPct, g.coolHours, g.extraMarginPct, true);
          return `
        <tr>
          <td>${itemCellHtml(g.name, g.id)} ${tBadge}</td>
          <td class="num">${g.closedExpired} exp. / ${g.posts} posts</td>
          <td class="num dim-val">${moneyHtml(g.depositsPaid)}</td>
          <td class="num">${moneyHtml(val, true)}</td>
        </tr>`;
        })
        .join("") || '<tr><td colspan="4" class="dim-val">Aucune perte enregistrée !</td></tr>';
  }

  function renderWealthTab() {
    const w = state.data.wealth;
    if (!w) return;

    const totalCard = w.hasSavedCash
      ? {
          cls: "pos",
          label: "Fortune Globale Réaliste",
          value: moneyHtml(w.totalRealisticWealth),
          sub: `Cash ${moneyPlain(w.cash)} + Attente ${moneyPlain(w.pendingGold)} + Stock réaliste ${moneyPlain(w.stockRealistic)}`,
        }
      : {
          cls: "info",
          label: "Fortune Globale (Cash en attente)",
          value: moneyHtml(w.stockRealistic),
          sub: "Fais un /reload en jeu pour inclure aussi ton or liquide en sac !",
        };

    const cards = [
      totalCard,
      {
        cls: w.realisticLatent >= 0 ? "pos" : "neg",
        label: "Valeur Réaliste du Stock",
        value: moneyHtml(w.stockRealistic),
        sub: `Payé ${moneyPlain(w.stockCost)} · Écart réaliste : ${moneyHtml(w.realisticLatent, true)}`,
      },
      {
        cls: "purple",
        label: "Fourchette du Stock",
        value: `${moneyPlain(w.stockFloor)} → ${moneyPlain(w.stockTarget)}`,
        sub: "Plancher liquidation immédiate ↔ Plafond si tout part aux cibles",
      },
      {
        cls: w.realisticNetGain >= 0 ? "pos" : "neg",
        label: "Vrai Gain Net Depuis Jour 1",
        value: moneyHtml(w.realisticNetGain, true),
        sub: `Réalisé ${moneyPlain(w.realizedProfit, true)} + Latent réaliste ${moneyPlain(w.realisticLatent, true)}`,
      },
    ];

    $("wealthKpiGrid").innerHTML = cards
      .map(
        (c) => `
      <div class="kpi-card ${c.cls}">
        <div class="kpi-label">${c.label}</div>
        <div class="kpi-value">${c.value}</div>
        <div class="kpi-sub">${c.sub}</div>
      </div>`
      )
      .join("");

    // Valuation table
    const q = $("valSearch").value.trim().toLowerCase();
    const sortMode = $("valSort").value;
    let rows = state.data.openPositions.filter(
      (p) => !q || p.name.toLowerCase().includes(q) || String(p.id) === q
    );
    rows.sort((a, b) => {
      if (sortMode === "realisticLoss") return a.realisticProfit - b.realisticProfit;
      if (sortMode === "realisticGain") return b.realisticProfit - a.realisticProfit;
      return (b[sortMode] ?? 0) - (a[sortMode] ?? 0);
    });

    $("valuationTable").querySelector("tbody").innerHTML =
      rows
        .map((p) => {
          const hCls = `health-${p.valuationHealth || "neutral"}`;
          return `
        <tr>
          <td>${itemCellHtml(p.name, p.id)}</td>
          <td>${stratTag(p.kind)}</td>
          <td class="num">${p.unitsOpen}${p.unitsPending ? ` <span class="dim-val" title="Déjà vendus à l'HV, or en livraison (+~1h)">(+${p.unitsPending} livr.)</span>` : ""}</td>
          <td class="num">${moneyHtml(p.openCost)}</td>
          <td class="num dim-val">${moneyHtml(p.floorValue)}</td>
          <td class="num"><strong>${moneyHtml(p.realisticValue)}</strong></td>
          <td class="num dim-val">${moneyHtml(p.targetValue)}</td>
          <td class="num">${moneyHtml(p.realisticProfit, true)} <span class="dim-val">(${p.realisticRoiPct > 0 ? "+" : ""}${p.realisticRoiPct}%)</span></td>
          <td class="${hCls}">${escapeHtml(p.valuationBasis)} · ${p.ageHours}h</td>
        </tr>`;
        })
        .join("") || '<tr><td colspan="9" class="dim-val">Aucun stock ouvert.</td></tr>';
  }

  function drawWealthChart() {
    if (!state.data?.wealthTimeline) return;
    const pts = state.data.wealthTimeline;
    const canvas = $("wealthChart");
    const { ctx, w, h } = setupHiDPICanvas(canvas);
    ctx.clearRect(0, 0, w, h);
    if (!pts.length) return;

    const mode = state.wealthMode;
    let series = [];
    if (mode === "stock") {
      $("wealthChartSub").textContent = "Comparaison heure par heure entre ce que tu as payé ton stock et sa valeur réaliste à l'HV";
      series = [
        { key: "stockTarget", label: "Cible optimiste", color: "rgba(52, 211, 153, 0.55)", dash: [4, 4], width: 1.5 },
        { key: "stockCost", label: "Coût d'achat payé", color: "#94a3b8", dash: [], width: 1.8 },
        { key: "stockRealistic", label: "Valeur Réaliste du Stock", color: "#f5c451", dash: [], width: 2.6, fill: true },
        { key: "stockFloor", label: "Plancher Braderie (Min HV)", color: "#f87171", dash: [], width: 1.4 },
      ];
    } else if (mode === "total") {
      const hasCash = pts[pts.length - 1].estTotalWealth !== null;
      $("wealthChartSub").textContent = hasCash
        ? "Fortune globale estimée (Cash en poche + Ventes en attente + Valeur réaliste du stock)"
        : "En attente d'un /reload en jeu pour connaître ton solde d'or liquide — affichage de la Valeur Réaliste du Stock";
      series = hasCash
        ? [
            { key: "estTotalWealth", label: "Fortune Globale Réaliste", color: "#f5c451", dash: [], width: 2.6, fill: true },
            { key: "estCash", label: "Or liquide estimé (Cash)", color: "#38bdf8", dash: [4, 4], width: 1.7 },
            { key: "stockRealistic", label: "Stock Réaliste", color: "#34d399", dash: [], width: 1.7 },
          ]
        : [
            { key: "stockRealistic", label: "Valeur Réaliste du Stock", color: "#f5c451", dash: [], width: 2.6, fill: true },
            { key: "stockCost", label: "Coût payé", color: "#94a3b8", dash: [4, 4], width: 1.7 },
          ];
    } else {
      $("wealthChartSub").textContent = "Ta vraie création de richesse nette (Profits encaissés + Plus/moins-value réaliste du stock) vs le chiffre brut de l'addon";
      series = [
        { key: "realizedProfit", label: "Profit comptable affiché (ignore invendus)", color: "#34d399", dash: [5, 4], width: 1.7 },
        { key: "realisticNetGain", label: "Bilan Net Réaliste (Vérité économique)", color: "#f5c451", dash: [], width: 2.7, fill: true },
        { key: "floorNetGain", label: "Pire cas liquidation immédiate", color: "#f87171", dash: [], width: 1.4 },
      ];
    }

    $("wealthLegend").innerHTML = series
      .map(
        (s) => `
      <span class="legend-item">
        <span class="legend-swatch" style="background:${s.color}"></span>
        <span>${escapeHtml(s.label)}</span>
      </span>`
      )
      .join("");

    const pad = { l: 78, r: 18, t: 16, b: 28 };
    const pw = w - pad.l - pad.r;
    const ph = h - pad.t - pad.b;

    const allVals = [0];
    pts.forEach((p) => series.forEach((s) => { if (p[s.key] !== null && p[s.key] !== undefined) allVals.push(p[s.key]); }));
    const minV = Math.min(...allVals);
    const maxV = Math.max(1000, ...allVals);
    const spanV = maxV - minV || 1;
    const t0 = pts[0].t;
    const tSpan = Math.max(3600, pts[pts.length - 1].t - t0);

    const xOf = (t) => pad.l + ((t - t0) / tSpan) * pw;
    const yOf = (v) => pad.t + (1 - (v - minV) / spanV) * ph;

    ctx.strokeStyle = "rgba(139, 155, 180, 0.14)";
    ctx.lineWidth = 1;
    ctx.font = "11px Consolas, monospace";
    ctx.fillStyle = "#8b9bb4";
    ctx.textAlign = "right";
    for (let g = 0; g <= 4; g++) {
      const val = minV + (spanV * g) / 4;
      const y = yOf(val);
      ctx.beginPath();
      ctx.moveTo(pad.l, y);
      ctx.lineTo(w - pad.r, y);
      ctx.stroke();
      ctx.fillText(moneyPlain(val, mode === "net"), pad.l - 8, y + 4);
    }

    // Zero baseline if visible
    if (minV < 0 && maxV > 0) {
      const zy = yOf(0);
      ctx.strokeStyle = "rgba(255, 255, 255, 0.22)";
      ctx.beginPath();
      ctx.moveTo(pad.l, zy);
      ctx.lineTo(w - pad.r, zy);
      ctx.stroke();
    }

    series.forEach((s) => {
      if (s.fill) {
        const baseY = yOf(Math.max(minV, Math.min(0, maxV)));
        const grad = ctx.createLinearGradient(0, pad.t, 0, pad.t + ph);
        grad.addColorStop(0, "rgba(245, 196, 81, 0.24)");
        grad.addColorStop(1, "rgba(245, 196, 81, 0.01)");
        ctx.beginPath();
        ctx.moveTo(xOf(pts[0].t), baseY);
        pts.forEach((p) => ctx.lineTo(xOf(p.t), yOf(p[s.key] ?? 0)));
        ctx.lineTo(xOf(pts[pts.length - 1].t), baseY);
        ctx.closePath();
        ctx.fillStyle = grad;
        ctx.fill();
      }
      ctx.save();
      ctx.setLineDash(s.dash || []);
      ctx.strokeStyle = s.color;
      ctx.lineWidth = s.width;
      ctx.beginPath();
      pts.forEach((p, i) => {
        const x = xOf(p.t);
        const y = yOf(p[s.key] ?? 0);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      });
      ctx.stroke();
      ctx.restore();
    });

    ctx.fillStyle = "#8b9bb4";
    ctx.textAlign = "left";
    ctx.fillText(fmtDateTime(pts[0].t), pad.l, h - 6);
    ctx.textAlign = "right";
    ctx.fillText(fmtDateTime(pts[pts.length - 1].t), w - pad.r, h - 6);

    if (state.wealthHoverIdx !== null && pts[state.wealthHoverIdx]) {
      const hp = pts[state.wealthHoverIdx];
      const hx = xOf(hp.t);
      ctx.strokeStyle = "rgba(245, 196, 81, 0.5)";
      ctx.beginPath();
      ctx.moveTo(hx, pad.t);
      ctx.lineTo(hx, pad.t + ph);
      ctx.stroke();
      series.forEach((s) => {
        if (hp[s.key] !== null && hp[s.key] !== undefined) {
          ctx.fillStyle = s.color;
          ctx.beginPath();
          ctx.arc(hx, yOf(hp[s.key]), 4, 0, Math.PI * 2);
          ctx.fill();
        }
      });
    }

    canvas._pts = pts;
    canvas._series = series;
    canvas._signed = mode === "net";
    canvas._hitCalc = (mx) => {
      if (mx < pad.l || mx > w - pad.r) return null;
      const targetT = t0 + ((mx - pad.l) / pw) * tSpan;
      let best = 0;
      let bestDist = Infinity;
      for (let i = 0; i < pts.length; i++) {
        const d = Math.abs(pts[i].t - targetT);
        if (d < bestDist) {
          bestDist = d;
          best = i;
        }
      }
      return best;
    };
  }

  function renderPortfolio() {
    const q = $("posSearch").value.trim().toLowerCase();
    const kind = $("posKindFilter").value;
    const sortBy = $("posSort").value;

    let rows = state.data.openPositions.filter((p) => {
      if (kind && p.kind !== kind) return false;
      if (q && !p.name.toLowerCase().includes(q) && String(p.id) !== q) return false;
      return true;
    });

    rows.sort((a, b) => {
      if (sortBy === "marketLatentProfit") return a.marketLatentProfit - b.marketLatentProfit;
      return (b[sortBy] ?? 0) - (a[sortBy] ?? 0);
    });

    const totalFilteredCost = rows.reduce((acc, r) => acc + r.openCost, 0);
    $("portfolioSummarySub").textContent = `${rows.length} position(s) affichée(s) pour ${moneyPlain(totalFilteredCost)} immobilisés · Clique un nom pour sa courbe HV`;

    $("positionsTable").querySelector("tbody").innerHTML =
      rows
        .map((p) => {
          const postedTxt = p.lastListedPrice && p.lastListedPrice !== p.targetPrice
            ? `${moneyHtml(p.lastListedPrice)} <span class="dim-val">(cible ${moneyPlain(p.targetPrice)})</span>`
            : moneyHtml(p.targetPrice);
          let mktCls = "";
          if (p.marketPrice) {
            if (p.marketPrice >= p.targetPrice) mktCls = "pos-val";
            else if (p.marketPrice < p.unitCost) mktCls = "neg-val";
          }
          const ageCls = p.ageHours >= 24 ? "neg-val" : p.ageHours >= 12 ? "gold-coin" : "dim-val";
          return `
        <tr>
          <td>${itemCellHtml(p.name, p.id)}</td>
          <td>${stratTag(p.kind)}</td>
          <td class="num">${p.unitsOpen} <span class="dim-val">/ ${p.unitsBought}</span></td>
          <td class="num">${moneyHtml(p.unitCost)}</td>
          <td class="num">${moneyHtml(p.openCost)}</td>
          <td class="num">${postedTxt}</td>
          <td class="num ${mktCls}">${p.marketPrice ? moneyHtml(p.marketPrice) : "—"}</td>
          <td class="num">${moneyHtml(p.projectedProfit, true)} <span class="dim-val">(${p.projectedRoiPct}%)</span></td>
          <td class="num dim-val">${moneyHtml(p.depositsNet)}</td>
          <td class="num ${ageCls}">${p.ageHours}h</td>
          <td><button class="btn btn-xs" data-copy-drop="${p.id}" title="Copier /qf drop ${p.id}">/qf drop</button></td>
        </tr>`;
        })
        .join("") || '<tr><td colspan="11" class="dim-val">Aucune position ouverte correspondante.</td></tr>';
  }

  function renderClosedAndRecords() {
    const q = $("closedSearch").value.trim().toLowerCase();
    const kind = $("closedKindFilter").value;
    const outcome = $("closedOutcomeFilter").value;

    const closedRows = state.data.closedFlips.filter((c) => {
      if (kind && c.kind !== kind) return false;
      if (outcome === "won" && c.profit <= 0) return false;
      if (outcome === "lost" && c.profit > 0) return false;
      if (q && !c.name.toLowerCase().includes(q)) return false;
      return true;
    });

    $("closedTable").querySelector("tbody").innerHTML =
      closedRows
        .map((c) => {
          const roiCls = c.profit >= 0 ? "pos-val" : "neg-val";
          return `
        <tr>
          <td class="dim-val">${fmtDateTime(c.closedAt)}</td>
          <td>${itemCellHtml(c.name, c.id)} ${c.dropped ? '<span class="badge">drop</span>' : ""}</td>
          <td>${stratTag(c.kind)}</td>
          <td class="num">${c.unitsSold}/${c.unitsBought}</td>
          <td class="num">${moneyHtml(c.cost)}</td>
          <td class="num">${moneyHtml(c.proceeds)}</td>
          <td class="num dim-val">${moneyHtml(c.deposits)}</td>
          <td class="num">${moneyHtml(c.profit, true)}</td>
          <td class="num ${roiCls}">${c.roiPct > 0 ? "+" : ""}${c.roiPct}%</td>
          <td class="num">${c.posts} <span class="dim-val">(${c.expired} exp)</span></td>
          <td class="num">${c.durationHours !== null ? `${c.durationHours}h` : "—"}</td>
        </tr>`;
        })
        .join("") || '<tr><td colspan="11" class="dim-val">Aucun flip clôturé correspondant.</td></tr>';

    // Records
    const scoreMin = state.data.settings?.scoreMin ?? 40;
    const pausedCount = state.data.records.filter((r) => r.tier === "cooldown").length;
    const probeCount = state.data.records.filter((r) => r.tier === "probe").length;
    $("recordsSub").textContent = `${state.data.records.length} marchandises suivies · ${pausedCount} en pause temporaire · ${probeCount} en phase Sonde · scoreMin = ${scoreMin}`;
    const rq = $("recSearch").value.trim().toLowerCase();
    const rt = $("recTierFilter").value;
    const recs = state.data.records.filter((r) => {
      if (rt && r.tier !== rt) return false;
      if (rq && !r.name.toLowerCase().includes(rq)) return false;
      return true;
    });

    $("recordsTable").querySelector("tbody").innerHTML = recs
      .map((r) => {
        const sCls = r.score >= 70 ? "score-high" : r.score >= scoreMin ? "score-mid" : "score-low";
        const marginHtml = r.extraMarginPct > 0
          ? `<span class="gold-coin">+${r.extraMarginPct}%</span>`
          : '<span class="dim-val">normale</span>';
        const banTarget = r.id || r.name;
        const actionBtn = r.tier === "banned"
          ? `<button class="btn btn-xs" data-copy-unban="${escapeHtml(banTarget)}" title="Réautoriser cet objet">/qf unban</button>`
          : `<button class="btn btn-xs" data-copy-ban="${escapeHtml(banTarget)}" title="Bannir manuellement cet objet">/qf ban</button>`;
        return `
      <tr>
        <td class="num"><span class="score-pill ${sCls}">${r.score}</span></td>
        <td>${itemCellHtml(r.name, r.id)}</td>
        <td>${tierBadgeHtml(r.tier, r.sizeMultPct, r.coolHours, r.extraMarginPct, false)}</td>
        <td class="num">${marginHtml}</td>
        <td class="num">${r.posted} <span class="dim-val">(${r.rawPosts}p, ${r.dryPosts} à vide)</span></td>
        <td class="num">${r.sellThroughPct}% <span class="dim-val">(${r.sold}u)</span></td>
        <td class="num">${r.soldPerHour}/h</td>
        <td class="num dim-val">${moneyHtml(r.depLost)} <span class="dim-val">(${r.expired} exp)</span></td>
        <td class="num">${moneyHtml(r.netLedgerProfit, true)}</td>
        <td>${actionBtn}</td>
      </tr>`;
      })
      .join("") || '<tr><td colspan="10" class="dim-val">Aucune marchandise dans ce profil.</td></tr>';
  }

  function renderLedgerAndDiag() {
    // Signals
    $("signalsTable").querySelector("tbody").innerHTML = state.data.signals
      .map(
        (s) => `
      <tr>
        <td>${stratTag(s.kind)}</td>
        <td class="num">${s.resolved} <span class="dim-val">(+${s.open} en attente)</span></td>
        <td class="num">${s.hit} / ${s.resolved}</td>
        <td class="num ${s.hitRatePct >= 70 ? "pos-val" : "gold-coin"}">${s.hitRatePct !== null ? `${s.hitRatePct}%` : "—"}</td>
        <td class="num">${s.medianMinutes !== null ? `${s.medianMinutes} min` : "—"}</td>
      </tr>`
      )
      .join("");

    // Diagnostics
    const dg = state.data.diag || {};
    const errs = state.data.errors || [];
    const ratePct = dg.ticks > 0 ? Math.round(((dg.rateTicks || 0) / dg.ticks) * 100) : 0;
    $("diagBox").innerHTML = `
      <div class="diag-grid">
        <div class="diag-stat"><div class="k">Scans complets</div><div class="v">${dg.fullPass ?? 0}</div></div>
        <div class="diag-stat"><div class="k">Objets dernier scan</div><div class="v">${dg.lastGoods ?? 0}</div></div>
        <div class="diag-stat"><div class="k">Checks envoyés / OK</div><div class="v">${dg.searchOk ?? 0} / ${dg.searchSent ?? 0}</div></div>
        <div class="diag-stat"><div class="k">Freiné par rate-limit</div><div class="v">${ratePct}%</div></div>
      </div>
      <div class="card-sub">
        ${errs.length === 0 ? "✅ Aucune erreur Lua enregistrée dans QuickFlipDB.errors." : `⚠️ ${errs.length} erreur(s) enregistrée(s) : ${escapeHtml(errs[errs.length - 1].msg)}`}
      </div>
    `;

    // Ledger
    const lq = $("ledgerSearch").value.trim().toLowerCase();
    const lk = $("ledgerKindFilter").value;
    const rows = state.data.ledger.filter((e) => {
      if (lq && !e.name.toLowerCase().includes(lq)) return false;
      if (lk === "buy" && !e.kind.startsWith("buy") && e.kind !== "vendor buy") return false;
      if (lk === "sale" && !(e.kind === "sale" || e.kind === "sale to vendor" || e.kind.startsWith("sale (booked") || e.kind === "vendor sale")) return false;
      if (lk === "post" && e.kind !== "post" && e.kind !== "deposit") return false;
      if (lk === "other" && (e.kind.startsWith("buy") || e.kind === "post" || e.kind === "sale" || e.kind.startsWith("sale (booked"))) return false;
      return true;
    });

    $("ledgerTable").querySelector("tbody").innerHTML = rows
      .slice(0, 400)
      .map(
        (e) => `
      <tr>
        <td class="dim-val">${fmtDateTime(e.t)}</td>
        <td><span class="badge">${escapeHtml(e.kind)}</span></td>
        <td>${itemCellHtml(e.name, e.id)}</td>
        <td class="num">${e.qty}</td>
        <td class="num">${e.unitPrice !== null ? moneyHtml(e.unitPrice) : "—"}</td>
        <td class="num">${moneyHtml(e.gold, true)}</td>
        <td class="num">${e.profit !== null ? moneyHtml(e.profit, true) : '<span class="dim-val">—</span>'}</td>
      </tr>`
      )
      .join("");
  }

  // -------------------------------------------------------------------------
  // Interactive Profit Chart (Canvas)
  // -------------------------------------------------------------------------
  function setupHiDPICanvas(canvas) {
    const rect = canvas.parentElement.getBoundingClientRect();
    const dpr = window.devicePixelRatio || 1;
    const w = Math.max(260, Math.floor(rect.width));
    const h = Math.max(110, Math.floor(rect.height));
    if (canvas.width !== w * dpr || canvas.height !== h * dpr) {
      canvas.width = w * dpr;
      canvas.height = h * dpr;
    }
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    return { ctx, w, h };
  }

  function drawProfitChart() {
    if (!state.data) return;
    const canvas = $("profitChart");
    const { ctx, w, h } = setupHiDPICanvas(canvas);
    ctx.clearRect(0, 0, w, h);

    const pad = { l: 74, r: 18, t: 16, b: 28 };
    const pw = w - pad.l - pad.r;
    const ph = h - pad.t - pad.b;

    if (state.chartMode === "cum") {
      $("chartSub").textContent = "Profit net cumulé au fil des opérations (survole pour le détail)";
      const pts = state.data.profitCurve;
      if (!pts.length) return;

      const vals = pts.map((p) => p.cum);
      const minV = Math.min(0, ...vals);
      const maxV = Math.max(1000, ...vals);
      const spanV = maxV - minV || 1;

      const xOf = (i) => pad.l + (pts.length === 1 ? pw / 2 : (i / (pts.length - 1)) * pw);
      const yOf = (v) => pad.t + (1 - (v - minV) / spanV) * ph;

      // Grid lines
      ctx.strokeStyle = "rgba(139, 155, 180, 0.14)";
      ctx.lineWidth = 1;
      ctx.font = "11px Consolas, monospace";
      ctx.fillStyle = "#8b9bb4";
      ctx.textAlign = "right";
      for (let g = 0; g <= 4; g++) {
        const val = minV + (spanV * g) / 4;
        const y = yOf(val);
        ctx.beginPath();
        ctx.moveTo(pad.l, y);
        ctx.lineTo(w - pad.r, y);
        ctx.stroke();
        ctx.fillText(moneyPlain(val), pad.l - 8, y + 4);
      }

      // Area fill
      const zeroY = yOf(0);
      const grad = ctx.createLinearGradient(0, pad.t, 0, pad.t + ph);
      grad.addColorStop(0, "rgba(52, 211, 153, 0.32)");
      grad.addColorStop(1, "rgba(52, 211, 153, 0.01)");

      ctx.beginPath();
      ctx.moveTo(xOf(0), zeroY);
      pts.forEach((p, i) => ctx.lineTo(xOf(i), yOf(p.cum)));
      ctx.lineTo(xOf(pts.length - 1), zeroY);
      ctx.closePath();
      ctx.fillStyle = grad;
      ctx.fill();

      // Main line
      ctx.beginPath();
      pts.forEach((p, i) => {
        const x = xOf(i);
        const y = yOf(p.cum);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      });
      ctx.strokeStyle = "#34d399";
      ctx.lineWidth = 2.2;
      ctx.stroke();

      // X labels
      ctx.textAlign = "left";
      ctx.fillText(fmtDateTime(pts[0].t), pad.l, h - 6);
      ctx.textAlign = "right";
      ctx.fillText(fmtDateTime(pts[pts.length - 1].t), w - pad.r, h - 6);

      // Hover marker
      if (state.profitHoverIdx !== null && pts[state.profitHoverIdx]) {
        const idx = state.profitHoverIdx;
        const hx = xOf(idx);
        const hy = yOf(pts[idx].cum);
        ctx.strokeStyle = "rgba(245, 196, 81, 0.55)";
        ctx.lineWidth = 1;
        ctx.beginPath();
        ctx.moveTo(hx, pad.t);
        ctx.lineTo(hx, pad.t + ph);
        ctx.stroke();

        ctx.fillStyle = "#f5c451";
        ctx.beginPath();
        ctx.arc(hx, hy, 4.5, 0, Math.PI * 2);
        ctx.fill();
      }
      canvas._hitCalc = (mx) => {
        if (!pts.length || mx < pad.l || mx > w - pad.r) return null;
        const ratio = (mx - pad.l) / pw;
        return Math.max(0, Math.min(pts.length - 1, Math.round(ratio * (pts.length - 1))));
      };
    } else {
      const isDaily = state.chartMode === "daily";
      $("chartSub").textContent = isDaily
        ? "Profit net réalisé par jour calendaire"
        : "Profit net cumulé selon l'heure de la journée (00h–23h)";

      const bars = isDaily
        ? state.data.dailySeries.map((d) => ({
            label: d.date.slice(5),
            val: d.profit,
            extra: `${d.sales} ventes (${moneyPlain(d.income)}) · ${d.buys} achats · dépôts ${moneyPlain(d.deposits)}`,
          }))
        : state.data.hourlyProfit.map((v, hr) => ({
            label: `${String(hr).padStart(2, "0")}h`,
            val: v,
            extra: `Tranche ${String(hr).padStart(2, "0")}:00 – ${String(hr).padStart(2, "0")}:59`,
          }));

      if (!bars.length) return;
      const vals = bars.map((b) => b.val);
      const minV = Math.min(0, ...vals);
      const maxV = Math.max(1000, ...vals);
      const spanV = maxV - minV || 1;
      const yOf = (v) => pad.t + (1 - (v - minV) / spanV) * ph;
      const zeroY = yOf(0);

      ctx.strokeStyle = "rgba(139, 155, 180, 0.14)";
      ctx.font = "11px Consolas, monospace";
      ctx.fillStyle = "#8b9bb4";
      ctx.textAlign = "right";
      for (let g = 0; g <= 4; g++) {
        const val = minV + (spanV * g) / 4;
        const y = yOf(val);
        ctx.beginPath();
        ctx.moveTo(pad.l, y);
        ctx.lineTo(w - pad.r, y);
        ctx.stroke();
        ctx.fillText(moneyPlain(val), pad.l - 8, y + 4);
      }

      const slotW = pw / bars.length;
      const barW = Math.max(4, Math.min(42, slotW * 0.68));
      bars.forEach((b, i) => {
        const cx = pad.l + slotW * (i + 0.5);
        const y = yOf(b.val);
        const top = Math.min(y, zeroY);
        const bh = Math.max(2, Math.abs(zeroY - y));
        ctx.fillStyle = b.val >= 0 ? "#34d399" : "#f87171";
        if (state.profitHoverIdx === i) {
          ctx.fillStyle = "#f5c451";
        }
        ctx.fillRect(cx - barW / 2, top, barW, bh);

        if (bars.length <= 12 || i % 3 === 0) {
          ctx.fillStyle = "#8b9bb4";
          ctx.textAlign = "center";
          ctx.fillText(b.label, cx, h - 6);
        }
      });

      canvas._bars = bars;
      canvas._hitCalc = (mx) => {
        if (mx < pad.l || mx > w - pad.r) return null;
        return Math.max(0, Math.min(bars.length - 1, Math.floor(((mx - pad.l) / pw) * bars.length)));
      };
    }
  }

  // -------------------------------------------------------------------------
  // Market Explorer & 7-Day Item Price Chart
  // -------------------------------------------------------------------------
  function renderMarketList() {
    if (!state.data) return;
    const q = $("mktSearch").value.trim().toLowerCase();
    const namedOnly = $("mktNamedOnly").checked;
    const items = state.data.marketItems.filter((m) => {
      if (namedOnly && !m.hasName) return false;
      if (q && !m.name.toLowerCase().includes(q) && !String(m.id).includes(q)) return false;
      return true;
    });

    const listEl = $("marketList");
    listEl.innerHTML = items
      .slice(0, 200)
      .map(
        (m) => `
      <div class="mkt-row ${m.id === state.selectedMarketId ? "active" : ""}" data-mkt-id="${m.id}">
        <div style="min-width:0">
          <div class="mkt-name">${escapeHtml(m.name)}</div>
          <div class="mkt-sub">#${m.id} · ~${m.sold24h} vendus/24h · ${m.listed} listés</div>
        </div>
        <div class="num">${moneyHtml(m.minPrice)}</div>
      </div>`
      )
      .join("");

    if (!state.selectedMarketId && items.length > 0) {
      loadMarketItem(items[0].id);
    }
  }

  async function loadMarketItem(id) {
    state.selectedMarketId = Number(id);
    renderMarketList();
    try {
      const faction = state.data?.activeFaction || "Horde";
      const res = await fetch(`/api/history?id=${state.selectedMarketId}&faction=${encodeURIComponent(faction)}`);
      const json = await res.json();
      if (json.ok) {
        state.marketHistory = json;
        drawMarketCharts();
      }
    } catch (_) {
      // ignore transient error
    }
  }

  function drawMarketCharts() {
    const hist = state.marketHistory;
    if (!hist || !hist.points.length) return;

    const lastTs = hist.points[hist.points.length - 1].t;
    const cutoff = lastTs - state.marketHours * 3600;
    const pts = hist.points.filter((p) => p.t >= cutoff);
    if (!pts.length) return;

    const minLo = Math.min(...pts.map((p) => p.lo));
    const maxHi = Math.max(...pts.map((p) => p.hi));
    const totalSold = pts.reduce((a, p) => a + p.s, 0);
    const vText = hist.vendor?.p ? ` · Prix PNJ : ${moneyPlain(hist.vendor.p)} (${hist.vendor.npc || "vendeur"})` : "";

    $("mktTitle").textContent = `${hist.name} (#${hist.id})`;
    $("mktMeta").textContent = `Dernier prix : ${moneyPlain(pts[pts.length - 1].lo)} · Fourchette ${state.marketHours}h : ${moneyPlain(minLo)} – ${moneyPlain(maxHi)} · Volume écoulé : ~${totalSold} u${vText}`;

    // Price Chart
    const pCanvas = $("marketChart");
    const { ctx, w, h } = setupHiDPICanvas(pCanvas);
    ctx.clearRect(0, 0, w, h);

    const pad = { l: 74, r: 16, t: 14, b: 24 };
    const pw = w - pad.l - pad.r;
    const ph = h - pad.t - pad.b;

    const vendorP = hist.vendor?.p ? Number(hist.vendor.p) : null;
    const yMin = Math.max(0, Math.min(minLo, vendorP ?? minLo) * 0.95);
    const yMax = Math.max(maxHi, vendorP ?? 0) * 1.04 || 10;
    const spanY = yMax - yMin || 1;
    const t0 = pts[0].t;
    const tSpan = Math.max(600, pts[pts.length - 1].t - t0);

    const xOf = (t) => pad.l + ((t - t0) / tSpan) * pw;
    const yOf = (v) => pad.t + (1 - (v - yMin) / spanY) * ph;

    ctx.strokeStyle = "rgba(139, 155, 180, 0.14)";
    ctx.font = "11px Consolas, monospace";
    ctx.fillStyle = "#8b9bb4";
    ctx.textAlign = "right";
    for (let g = 0; g <= 4; g++) {
      const val = yMin + (spanY * g) / 4;
      const y = yOf(val);
      ctx.beginPath();
      ctx.moveTo(pad.l, y);
      ctx.lineTo(w - pad.r, y);
      ctx.stroke();
      ctx.fillText(moneyPlain(val), pad.l - 8, y + 4);
    }

    // Hi-Lo band
    ctx.beginPath();
    pts.forEach((p, i) => {
      const x = xOf(p.t);
      const y = yOf(p.hi);
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    });
    for (let i = pts.length - 1; i >= 0; i--) {
      ctx.lineTo(xOf(pts[i].t), yOf(pts[i].lo));
    }
    ctx.closePath();
    ctx.fillStyle = "rgba(56, 189, 248, 0.16)";
    ctx.fill();

    // Vendor price reference line
    if (vendorP) {
      const vy = yOf(vendorP);
      ctx.save();
      ctx.setLineDash([5, 5]);
      ctx.strokeStyle = "#c084fc";
      ctx.beginPath();
      ctx.moveTo(pad.l, vy);
      ctx.lineTo(w - pad.r, vy);
      ctx.stroke();
      ctx.restore();
    }

    // Lowest price line
    ctx.beginPath();
    pts.forEach((p, i) => {
      const x = xOf(p.t);
      const y = yOf(p.lo);
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    });
    ctx.strokeStyle = "#f5c451";
    ctx.lineWidth = 2;
    ctx.stroke();

    ctx.textAlign = "left";
    ctx.fillStyle = "#8b9bb4";
    ctx.fillText(fmtDateTime(pts[0].t), pad.l, h - 5);
    ctx.textAlign = "right";
    ctx.fillText(fmtDateTime(pts[pts.length - 1].t), w - pad.r, h - 5);

    if (state.marketHoverIdx !== null && pts[state.marketHoverIdx]) {
      const hp = pts[state.marketHoverIdx];
      const hx = xOf(hp.t);
      ctx.strokeStyle = "rgba(255,255,255,0.35)";
      ctx.beginPath();
      ctx.moveTo(hx, pad.t);
      ctx.lineTo(hx, pad.t + ph);
      ctx.stroke();
      ctx.fillStyle = "#f5c451";
      ctx.beginPath();
      ctx.arc(hx, yOf(hp.lo), 4, 0, Math.PI * 2);
      ctx.fill();
    }

    pCanvas._pts = pts;
    pCanvas._hitCalc = (mx) => {
      if (mx < pad.l || mx > w - pad.r) return null;
      const targetT = t0 + ((mx - pad.l) / pw) * tSpan;
      let best = 0;
      let bestDist = Infinity;
      for (let i = 0; i < pts.length; i++) {
        const d = Math.abs(pts[i].t - targetT);
        if (d < bestDist) {
          bestDist = d;
          best = i;
        }
      }
      return best;
    };

    // Volume & Listed sub-chart
    const vCanvas = $("volumeChart");
    const vc = setupHiDPICanvas(vCanvas);
    const vctx = vc.ctx;
    vctx.clearRect(0, 0, vc.w, vc.h);
    const vph = vc.h - 24;
    const maxS = Math.max(1, ...pts.map((p) => p.s));
    const maxQ = Math.max(1, ...pts.map((p) => p.q));

    vctx.fillStyle = "#8b9bb4";
    vctx.font = "11px Consolas, monospace";
    vctx.textAlign = "right";
    vctx.fillText(`${maxS} vendus`, pad.l - 8, 14);

    const bw = Math.max(2, pw / Math.max(20, pts.length));
    pts.forEach((p) => {
      if (p.s <= 0) return;
      const x = xOf(p.t);
      const bh = (p.s / maxS) * (vph - 8);
      vctx.fillStyle = "rgba(52, 211, 153, 0.65)";
      vctx.fillRect(x - bw / 2, 6 + (vph - 8 - bh), bw, bh);
    });

    vctx.beginPath();
    pts.forEach((p, i) => {
      const x = xOf(p.t);
      const y = 6 + (1 - p.q / maxQ) * (vph - 8);
      if (i === 0) vctx.moveTo(x, y);
      else vctx.lineTo(x, y);
    });
    vctx.strokeStyle = "rgba(139, 155, 180, 0.55)";
    vctx.lineWidth = 1.3;
    vctx.stroke();
  }

  function renderAll() {
    if (!state.data) return;
    renderHeader();
    renderKPIs();
    renderInsights();
    renderStrategies();
    renderTopFlop();
    renderWealthTab();
    renderPortfolio();
    renderClosedAndRecords();
    renderMarketList();
    renderLedgerAndDiag();
    requestAnimationFrame(() => {
      drawProfitChart();
      if (state.activeTab === "wealth") drawWealthChart();
      if (state.activeTab === "market") drawMarketCharts();
    });
  }

  // -------------------------------------------------------------------------
  // Event Listeners
  // -------------------------------------------------------------------------
  function switchTab(tabKey) {
    state.activeTab = tabKey;
    document.querySelectorAll("#mainTabs .tab-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.tab === tabKey);
    });
    document.querySelectorAll(".tab-panel").forEach((p) => {
      p.classList.toggle("active", p.id === `tab-${tabKey}`);
    });
    requestAnimationFrame(() => {
      if (tabKey === "overview") drawProfitChart();
      if (tabKey === "wealth") drawWealthChart();
      if (tabKey === "market") drawMarketCharts();
    });
  }

  document.addEventListener("click", (e) => {
    const tabBtn = e.target.closest("#mainTabs .tab-btn");
    if (tabBtn) {
      switchTab(tabBtn.dataset.tab);
      return;
    }

    const jump = e.target.closest("[data-jump-item]");
    if (jump) {
      const iid = Number(jump.dataset.jumpItem);
      $("mktNamedOnly").checked = false;
      $("mktSearch").value = "";
      switchTab("market");
      loadMarketItem(iid);
      return;
    }

    const mktRow = e.target.closest("[data-mkt-id]");
    if (mktRow) {
      loadMarketItem(Number(mktRow.dataset.mktId));
      return;
    }

    const dropBtn = e.target.closest("[data-copy-drop]");
    if (dropBtn) {
      const cmd = `/qf drop ${dropBtn.dataset.copyDrop}`;
      navigator.clipboard?.writeText(cmd);
      showToast(`Commande copiée : ${cmd} (colle-la dans le chat WoW)`);
      return;
    }

    const banBtn = e.target.closest("[data-copy-ban]");
    if (banBtn) {
      const cmd = `/qf ban ${banBtn.dataset.copyBan}`;
      navigator.clipboard?.writeText(cmd);
      showToast(`Commande copiée : ${cmd} (colle-la dans le chat WoW)`);
      return;
    }

    const unbanBtn = e.target.closest("[data-copy-unban]");
    if (unbanBtn) {
      const cmd = `/qf unban ${unbanBtn.dataset.copyUnban}`;
      navigator.clipboard?.writeText(cmd);
      showToast(`Commande copiée : ${cmd} (colle-la dans le chat WoW)`);
    }
  });

  $("refreshBtn").addEventListener("click", () => loadData(false));
  $("charSelect").addEventListener("change", (e) => {
    state.activeChar = e.target.value;
    loadData(false);
  });

  $("chartModeGroup").addEventListener("click", (e) => {
    const btn = e.target.closest(".seg-btn");
    if (!btn) return;
    state.chartMode = btn.dataset.mode;
    state.profitHoverIdx = null;
    $("profitTooltip").hidden = true;
    document.querySelectorAll("#chartModeGroup .seg-btn").forEach((b) => b.classList.toggle("active", b === btn));
    drawProfitChart();
  });

  $("topFlopScope").addEventListener("click", (e) => {
    const btn = e.target.closest(".seg-btn");
    if (!btn) return;
    state.topFlopScope = btn.dataset.scope;
    document.querySelectorAll("#topFlopScope .seg-btn").forEach((b) => b.classList.toggle("active", b === btn));
    renderTopFlop();
  });

  $("perfSubTabs").addEventListener("click", (e) => {
    const btn = e.target.closest(".seg-btn");
    if (!btn) return;
    const sub = btn.dataset.sub;
    document.querySelectorAll("#perfSubTabs .seg-btn").forEach((b) => b.classList.toggle("active", b === btn));
    $("closedFlipsCard").hidden = sub !== "closed";
    $("recordsCard").hidden = sub !== "records";
  });

  $("mktRangeGroup").addEventListener("click", (e) => {
    const btn = e.target.closest(".seg-btn");
    if (!btn) return;
    state.marketHours = Number(btn.dataset.hours);
    document.querySelectorAll("#mktRangeGroup .seg-btn").forEach((b) => b.classList.toggle("active", b === btn));
    drawMarketCharts();
  });

  ["posSearch", "posKindFilter", "posSort"].forEach((id) => {
    $(id).addEventListener("input", renderPortfolio);
    $(id).addEventListener("change", renderPortfolio);
  });

  ["valSearch", "valSort"].forEach((id) => {
    $(id).addEventListener("input", renderWealthTab);
    $(id).addEventListener("change", renderWealthTab);
  });

  $("wealthModeGroup").addEventListener("click", (e) => {
    const btn = e.target.closest(".seg-btn");
    if (!btn) return;
    state.wealthMode = btn.dataset.wmode;
    state.wealthHoverIdx = null;
    $("wealthTooltip").hidden = true;
    document.querySelectorAll("#wealthModeGroup .seg-btn").forEach((b) => b.classList.toggle("active", b === btn));
    drawWealthChart();
  });

  ["closedSearch", "closedKindFilter", "closedOutcomeFilter", "recSearch", "recTierFilter"].forEach((id) => {
    $(id).addEventListener("input", renderClosedAndRecords);
    $(id).addEventListener("change", renderClosedAndRecords);
  });

  ["mktSearch", "mktNamedOnly"].forEach((id) => {
    $(id).addEventListener("input", renderMarketList);
    $(id).addEventListener("change", renderMarketList);
  });

  ["ledgerSearch", "ledgerKindFilter"].forEach((id) => {
    $(id).addEventListener("input", renderLedgerAndDiag);
    $(id).addEventListener("change", renderLedgerAndDiag);
  });

  // Profit chart hover
  const pCanvas = $("profitChart");
  pCanvas.addEventListener("mousemove", (e) => {
    if (!pCanvas._hitCalc || !state.data) return;
    const rect = pCanvas.getBoundingClientRect();
    const mx = e.clientX - rect.left;
    const idx = pCanvas._hitCalc(mx);
    state.profitHoverIdx = idx;
    drawProfitChart();
    const tip = $("profitTooltip");
    if (idx === null) {
      tip.hidden = true;
      return;
    }
    if (state.chartMode === "cum") {
      const pt = state.data.profitCurve[idx];
      tip.innerHTML = `
        <div class="dim-val">${fmtDateTime(pt.t)}</div>
        <div style="font-weight:700;margin:2px 0">${escapeHtml(pt.name)} (x${pt.qty})</div>
        <div>Opération (${escapeHtml(pt.kind)}) : ${moneyHtml(pt.delta, true)}</div>
        <div>Cumulé : ${moneyHtml(pt.cum, true)}</div>
      `;
    } else {
      const b = pCanvas._bars[idx];
      tip.innerHTML = `
        <div style="font-weight:700">${escapeHtml(b.label)}</div>
        <div>Résultat net : ${moneyHtml(b.val, true)}</div>
        <div class="dim-val" style="margin-top:2px">${escapeHtml(b.extra)}</div>
      `;
    }
    tip.hidden = false;
    tip.style.left = `${Math.min(rect.width - 210, Math.max(8, mx + 14))}px`;
    tip.style.top = `14px`;
  });
  pCanvas.addEventListener("mouseleave", () => {
    state.profitHoverIdx = null;
    $("profitTooltip").hidden = true;
    drawProfitChart();
  });

  // Market chart hover
  const mCanvas = $("marketChart");
  mCanvas.addEventListener("mousemove", (e) => {
    if (!mCanvas._hitCalc || !mCanvas._pts) return;
    const rect = mCanvas.getBoundingClientRect();
    const mx = e.clientX - rect.left;
    const idx = mCanvas._hitCalc(mx);
    state.marketHoverIdx = idx;
    drawMarketCharts();
    const tip = $("marketTooltip");
    if (idx === null) {
      tip.hidden = true;
      return;
    }
    const pt = mCanvas._pts[idx];
    tip.innerHTML = `
      <div class="dim-val">${fmtDateTime(pt.t)}</div>
      <div>Prix bas : <strong>${moneyHtml(pt.lo)}</strong></div>
      <div>Prix haut : ${moneyHtml(pt.hi)}</div>
      <div>Listés : <strong>${pt.q}</strong> · Vendus : <span class="pos-val">${pt.s}</span></div>
    `;
    tip.hidden = false;
    tip.style.left = `${Math.min(rect.width - 205, Math.max(8, mx + 14))}px`;
    tip.style.top = `14px`;
  });
  mCanvas.addEventListener("mouseleave", () => {
    state.marketHoverIdx = null;
    $("marketTooltip").hidden = true;
    drawMarketCharts();
  });

  window.addEventListener("resize", () => {
    if (state.activeTab === "overview") drawProfitChart();
    if (state.activeTab === "wealth") drawWealthChart();
    if (state.activeTab === "market") drawMarketCharts();
  });

  // Wealth chart hover
  const wCanvas = $("wealthChart");
  wCanvas.addEventListener("mousemove", (e) => {
    if (!wCanvas._hitCalc || !wCanvas._pts) return;
    const rect = wCanvas.getBoundingClientRect();
    const mx = e.clientX - rect.left;
    const idx = wCanvas._hitCalc(mx);
    state.wealthHoverIdx = idx;
    drawWealthChart();
    const tip = $("wealthTooltip");
    if (idx === null) {
      tip.hidden = true;
      return;
    }
    const pt = wCanvas._pts[idx];
    const lines = wCanvas._series
      .filter((s) => pt[s.key] !== null && pt[s.key] !== undefined)
      .map((s) => `<div><span style="color:${s.color}">●</span> ${escapeHtml(s.label)} : <strong>${moneyHtml(pt[s.key], wCanvas._signed)}</strong></div>`)
      .join("");
    tip.innerHTML = `<div class="dim-val" style="margin-bottom:3px">${fmtDateTime(pt.t)}</div>${lines}`;
    tip.hidden = false;
    tip.style.left = `${Math.min(rect.width - 250, Math.max(8, mx + 14))}px`;
    tip.style.top = "14px";
  });
  wCanvas.addEventListener("mouseleave", () => {
    state.wealthHoverIdx = null;
    $("wealthTooltip").hidden = true;
    drawWealthChart();
  });

  // Boot
  loadData(false);
  setInterval(pollStatus, 2500);
})();
