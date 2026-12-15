// Multi-select pickers on the New/Edit Alert Group form.
//
// Each picker is a <details> holding a plain checkbox group, so the form still
// submits correctly with JS disabled (the server reads the repeated params and
// renders the collapsed labels itself). This adds what <details> lacks: a live
// summary label, filtering, clearing, and closing on outside click / Esc — plus
// swapping the destination field to match the selected alert type.
(function () {
  var form = document.getElementById('alert-form');
  if (!form) return;

  var pickers = Array.prototype.slice.call(form.querySelectorAll('.picker'));

  function boxes(picker) {
    return Array.prototype.slice.call(picker.querySelectorAll('input[type=checkbox]'));
  }

  function refresh(picker) {
    var labels = boxes(picker).filter(function (cb) { return cb.checked; })
      .map(function (cb) { return cb.dataset.label || cb.value; });
    var out = picker.querySelector('.picker-label');
    out.textContent = labels.length ? labels.join(', ') : picker.dataset.any;
    out.classList.toggle('is-any', labels.length === 0);
  }

  pickers.forEach(function (picker) {
    refresh(picker);

    picker.addEventListener('change', function () { refresh(picker); });

    var clear = picker.querySelector('.picker-clear');
    if (clear) {
      clear.addEventListener('click', function () {
        boxes(picker).forEach(function (cb) { cb.checked = false; });
        refresh(picker);
      });
    }

    var filter = picker.querySelector('.picker-filter');
    if (filter) {
      filter.addEventListener('input', function () {
        var needle = filter.value.trim().toLowerCase();
        picker.querySelectorAll('.picker-item').forEach(function (item) {
          var hit = item.textContent.toLowerCase().indexOf(needle) !== -1;
          item.classList.toggle('is-hidden', !hit);
        });
      });
    }
  });

  function closeAll(except) {
    pickers.forEach(function (p) {
      if (p !== except) p.open = false;
    });
  }

  // Only one picker open at a time, and clicking the page closes them.
  form.addEventListener('click', function (e) {
    var picker = e.target.closest('.picker');
    if (picker) {
      if (e.target.closest('summary')) closeAll(picker);
      return;
    }
    closeAll(null);
  });

  document.addEventListener('click', function (e) {
    if (!form.contains(e.target)) closeAll(null);
  });

  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape') closeAll(null);
  });

  // --- Actions: a list of THEN cards, each with its own type + frequency ---
  var list = document.getElementById('action-list');
  var template = document.getElementById('action-template');
  var add = document.getElementById('add-action');
  if (!list) return;

  function cards() {
    return Array.prototype.slice.call(list.querySelectorAll('[data-action]'));
  }

  // The destination field's label and placeholder follow the alert type.
  function syncType(card) {
    var type = card.querySelector('.action-type');
    var opt = type.options[type.selectedIndex];
    card.querySelector('.action-target-label').textContent = opt.dataset.targetLabel;
    card.querySelector('.action-target').placeholder = opt.dataset.placeholder;
  }

  // Time Frequency only matters once # of Alerts is "recurring".
  function syncFrequency(card) {
    var count = card.querySelector('.action-count');
    card.querySelector('.action-frequency').classList.toggle('is-hidden', count.value !== 'recurring');
  }

  // Renumber the cards, and only offer Remove when there is more than one.
  function syncList() {
    var all = cards();
    all.forEach(function (card, i) {
      card.querySelector('.action-number').textContent = i + 1;
      card.querySelector('.action-remove').classList.toggle('is-hidden', all.length < 2);
    });
  }

  cards().forEach(syncFrequency);
  syncList();

  list.addEventListener('change', function (e) {
    var card = e.target.closest('[data-action]');
    if (!card) return;
    if (e.target.classList.contains('action-type')) syncType(card);
    if (e.target.classList.contains('action-count')) syncFrequency(card);
  });

  list.addEventListener('click', function (e) {
    if (!e.target.closest('.action-remove')) return;
    var card = e.target.closest('[data-action]');
    if (card && cards().length > 1) {
      card.remove();
      syncList();
    }
  });

  if (add && template) {
    add.addEventListener('click', function () {
      var card = template.content.firstElementChild.cloneNode(true);
      list.appendChild(card);
      syncFrequency(card);
      syncList();
      card.querySelector('.action-target').focus();
    });
  }
})();
