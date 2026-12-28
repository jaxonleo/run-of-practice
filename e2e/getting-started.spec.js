import { test, expect } from '@playwright/test';
import { stagingAdminClient, QA_WOLVES_TEAM_ID } from './staging-admin.js';

// The faster start: a sample practice, ready-made plans, a pasted roster.
const shot = (page, info, name) => process.env.SHOTS && page.screenshot({ path: `${process.env.SHOTS}/${info.project.name}-${name}.png` });

test('the sample practice runs from start to finish without an account', async ({ browser }) => {
  const context = await browser.newContext({ storageState: { cookies: [], origins: [] } });
  const page = await context.newPage();
  await page.goto('/sample?sport=Softball');
  await expect(page.getByText('Made-up players, nothing is saved.')).toBeVisible();
  const next = page.getByRole('button', { name: 'Next', exact: true });
  for (let i = 0; i < 30 && await next.isVisible(); i++) await next.click();
  await expect(next).not.toBeVisible();
  await context.close();
});

test('Builder: a ready-made practice fills the plan', async ({ page }, info) => {
  await page.goto('/builder/new');
  await page.getByRole('button', { name: 'Start with a Plan' }).first().click();
  await shot(page, info, 'plans');
  await page.getByText('First practice of the season', { exact: true }).click();
  await expect(page.getByText('Water Break', { exact: true }).first()).toBeVisible();
  await expect(page.getByText('Skill stations').first()).toBeVisible();
  await shot(page, info, 'plan-added');
});

test('Roster: pasted players are read, checked and added together', async ({ page }, info) => {
  const last = `Paste${Date.now()}${info.project.name}`;
  const admin = stagingAdminClient();
  try {
    await page.goto(`/team/${QA_WOLVES_TEAM_ID}/roster`);
    await page.getByRole('button', { name: 'Paste Roster' }).click();
    await page.getByLabel('One player on each line').fill(`Sam ${last}, 12\n${last}, Ava, 7\nSam ${last}`);
    await expect(page.getByText('Already added')).toBeVisible();
    await shot(page, info, 'paste');
    await page.getByRole('button', { name: 'Add 2 Players' }).click();
    await expect(page.getByRole('dialog', { name: 'Paste a roster' })).not.toBeVisible();
    await expect(page.getByText(last).first()).toBeVisible();
    const { data } = await admin.from('players').select('first_name,jersey_number').eq('last_name', last).order('first_name');
    expect(data).toEqual([{ first_name: 'Ava', jersey_number: '7' }, { first_name: 'Sam', jersey_number: '12' }]);
  } finally {
    await admin.from('players').delete().eq('last_name', last).eq('team_id', QA_WOLVES_TEAM_ID);
  }
});
