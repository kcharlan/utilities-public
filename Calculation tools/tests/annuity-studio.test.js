const assert = require('node:assert/strict');
const { test } = require('node:test');
const {
  calc,
  close,
  base,
  quote,
  dated,
  addMonths,
  cents,
  meetsTarget,
} = require('./helpers/annuity-studio');

test('periodic solves, balances, taxes and invalid terms', () => {
  for (const d of [0, 1])
    for (const f of [1, 2, 4, 12])
      for (const rate of [-3, 0, 5, 11]) {
        const inputs = { ...base, d, f, rate, term: 10, pay: 2000, solve: 'price' };
        const a = calc(inputs),
          r = (1 + rate / 100) ** (1 / f) - 1;
        const pv = a.rows.reduce((sum, x, i) => sum + x.amount / (1 + r) ** (i + 1 - d), 0);
        close(pv, a.price);
        for (const solve of ['rate', 'pay', 'term']) {
          const b = calc({ ...inputs, price: pv, solve });
          close(b.rate, rate);
          close(b.pay, 2000);
          assert.equal(b.n, 10 * f);
        }
        const c = calc({ ...inputs, price: pv * 0.96, solve: 'term' });
        close(
          c.rows.reduce((sum, x, i) => sum + x.amount / (1 + r) ** (i + 1 - d), 0),
          pv * 0.96,
        );
        assert.ok(c.last <= c.pay + 0.0001);
        let bal = c.price;
        for (const [i, x] of c.rows.entries()) {
          close(x.interest, i === 0 && d ? 0 : bal * r);
          close(x.principal + x.interest, x.amount);
          close(x.free + x.taxable, x.amount);
          close(x.net + x.levy, x.amount);
          bal = x.end;
        }
        assert.equal(bal, 0);
      }
  const a = calc(base);
  close(a.rate, 5.11702849);
  close(a.rows[0].free, 1041.15);
  assert.equal(a.cross, 152);
  assert.equal(calc({ ...base, basis: 0 }).rows[0].free, 0);
  assert.throws(() => calc({ ...base, solve: 'term', rate: 20 }));
  assert.throws(() => calc({ ...base, term: 1.02 }));
  assert.equal(calc({ ...base, pay: 500 }).cross, 0);
});

function exactAnnualPrefix() {
  const input = {
    ...quote,
    solve: 'term',
    f: 1,
    purchase: '2023-01-01',
    first: '2024-01-01',
    rate: '12.5',
    price: '800000000000.01',
    pay: '900000000000.01125',
  };
  const result = dated(input);
  assert.equal(result.n, 1);
  assert.equal(result.exact.last.toFixed(), '900000000000.01125');
  assert.equal(dated({ ...input, pay: '900000000000.011249995' }).n, 1);
  assert.equal(dated({ ...input, pay: '900000000000.011249994375' }).n, 2);
  assert.equal(
    dated({ ...input, pay: '900000000000.011250005625' }).exact.last.toFixed(),
    '900000000000.01125',
  );
}
function datedSolves() {
  assert.equal(addMonths('2024-02-29', 12), '2025-02-28');
  assert.equal(addMonths('0099-12-31', 2), '0100-02-28');
  for (const change of [
    { purchase: '2023-02-29' },
    { first: '2024-2-29' },
    { first: '0000-01-01' },
    { first: '2021-01-01' },
    { first: '9999-12-31' },
    { timing: 'next' },
    { f: 6 },
    { price: Infinity },
    { pay: '1000000000000.00000001' },
    { price: '.00499999999999999999' },
    { term: 1.1 },
    { tax: 101 },
    { basis: -1 },
  ]) {
    assert.throws(
      () => dated({ ...quote, ...change }),
      (ErrorFromVM) => !!ErrorFromVM.message,
    );
  }
  const month = dated({ ...quote, first: '2024-01-31', term: 1.25 });
  assert.equal(month.rows[1].date, '2024-02-29');
  assert.equal(month.rows[2].date, '2024-03-31');
  assert.equal(month.years.length, 2);
  assert.equal(month.years[1].amount, 3000);
  assert.equal(month.events[0].amount, -10000);
  assert.equal(month.events.length, 16);
  for (const f of [1, 2, 4, 12])
    for (const first of [quote.purchase, quote.first])
      for (const rate of [-5, 0, 8]) {
        const q = { ...quote, f, first, rate, term: 3, solve: 'price' };
        const a = dated(q),
          pv = a.rows.reduce(
            (v, row) =>
              v +
              row.amount /
                (1 + rate / 100) ** ((Date.parse(row.date) - Date.parse(q.purchase)) / 31536000000),
            0,
          );
        close(a.price, pv);
        close(a.rate, rate);
        assert.equal(a.netRate, a.rate);
        for (const solve of ['rate', 'pay', 'term']) {
          const b = dated({ ...q, price: a.exact.price.toFixed(15), solve });
          close(b.rate, rate);
          close(b.pay, 1000);
          assert.equal(b.n, 3 * f);
          let balance = pv;
          for (const row of b.rows) {
            close(balance - row.principal, row.end);
            close(row.interest + row.principal, row.amount);
            balance = row.end;
          }
          assert.equal(balance, 0);
        }
      }
  const single = { ...quote, term: 1, f: 1, price: 100, pay: 90, first: '2024-01-31' };
  close(dated(single).rate, -10);
  close(dated({ ...single, pay: 110 }).rate, 10);
  assert.equal(dated({ ...single, pay: 100 }).rate, 0);
  assert.ok(meetsTarget(dated({ ...single, pay: '104.999999995' }).exact.rate, '5'));
  const twoYears = {
    ...single,
    purchase: '2021-01-01',
    first: '2023-01-01',
    pay: '110.24999998950000000025',
  };
  assert.ok(meetsTarget(dated(twoYears).exact.rate, '5'));
  assert.ok(!meetsTarget(dated({ ...twoYears, pay: '110.2499999895000000002499999999999' }).exact.rate, '5'));
  assert.equal(
    dated({ ...twoYears, solve: 'price', pay: '25.00125', rate: -50 }).exact.price.toFixed(),
    '100.005',
  );
  assert.equal(
    dated({ ...twoYears, solve: 'pay', price: '100.005', rate: -50 }).exact.pay.toFixed(),
    '25.00125',
  );
  assert.equal(
    dated({ ...twoYears, solve: 'term', price: '100.005', rate: -50 }).exact.last.toFixed(),
    '25.00125',
  );
  assert.equal(
    dated({ ...single, solve: 'pay', price: '800000000000', rate: 25 }).exact.pay.toFixed(),
    '1000000000000',
  );
  assert.equal(dated({ ...single, first: '2023-02-01', pay: 200 }).rate, null);
  const today = { ...single, first: quote.purchase, timing: 'immediate', rate: 5, pay: 100 };
  for (const solve of ['rate', 'term', 'price', 'pay']) {
    const a = dated({ ...today, solve });
    assert.equal(a.rate, null);
    assert.equal(a.rows[0].principal, null);
    assert.equal(a.n, 1);
  }
  assert.equal(dated({ ...today, pay: 200, term: 3 }).rate, null);
  assert.throws(() => dated({ ...today, solve: 'term', pay: '100.000000000000000001' }), /exceed/);
  assert.throws(() => dated({ ...today, solve: 'term', pay: 1 }), /100 years/);
  const reduced = dated({ ...today, solve: 'term', pay: 45, rate: 0 });
  assert.equal(reduced.last, 10);
  const far = dated({ ...single, purchase: '0001-01-01', first: '9999-01-01', solve: 'term', rate: -99 });
  close(far.rate, -99);
  assert.equal(dated({ ...today, price: 10, pay: 10, term: 2, basis: '10.0049' }).remaining, 0);
  assert.equal(dated({ ...today, price: 10, pay: 10, term: 2, basis: '10.005' }).remaining, 0.005);
  const taxable = dated({ ...today, pay: 50, basis: 0, tax: 20, term: 4 });
  assert.equal(taxable.cross, 2);
  assert.equal(taxable.netCross, 3);
  assert.ok(taxable.netRate < taxable.rate);
  assert.equal(dated({ ...today, pay: '99.995' }).cross, 1);
  assert.equal(dated({ ...today, pay: '99.994999' }).cross, 0);
  assert.equal(cents('12.005').toFixed(), '12.01');
  assert.ok(meetsTarget('4.999999995', '5'));
  assert.ok(!meetsTarget('4.999999994', '5'));
  const long = dated({ ...quote, first: quote.purchase, solve: 'price', rate: 1e7, term: 100 });
  for (let i = 0; i < long.n; i++) {
    const row = long.rows[i];
    let suffix = 0;
    for (let j = i + 1; j < long.n; j++) suffix += 1000 / 100001 ** ((long.rows[j].days - row.days) / 365);
    close(row.end, suffix);
  }
}
test('dated solves, validation and rounding boundaries', datedSolves);
test('exact annual prefix at the last payment', exactAnnualPrefix);
