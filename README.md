# Grace Abundance Member Portal (live version)

Real sign-in, shared database, role rules and signed approvals, using Supabase. Hosted free on GitHub Pages.

## Set up (about 20 minutes)
1. Go to supabase.com, create a free project (note the database password).
2. SQL Editor > New query > paste all of `schema.sql` > Run.
3. Authentication > Providers > Email: keep it on. For a small society you may switch off "Confirm email" so members can sign in at once.
4. Project Settings > API: copy the Project URL and the `anon public` key into `config.js`.
5. Upload every file in this folder to your GitHub repository (replace the old `index.html`). Settings > Pages > deploy from `main`.
6. Authentication > URL Configuration: set Site URL to your GitHub Pages link.
7. Each founder opens the app and taps Create account.
8. Activate people and give offices. In Supabase SQL Editor run, with real emails (first Chairman only; later use the app):
   update profiles set role='chairman', status='active' where id=(select id from auth.users where email='CHAIRMAN_EMAIL');
   update profiles set role='vice_chairman', status='active' where id=(select id from auth.users where email='VICE_EMAIL');
   (repeat for secretary_general, treasurer, supervisory, and status='active' for members)

## What works now
Sign up with age and consent, admission by Chairman, balances from the ledger, Treasurer or Financial Secretary recording payments, loan calculator with server-checked rules (1 year contributor, savings minimums, 2x limit, repayment limits), approval chains with no self-approval, audit log, documents, installable app.

## Coming next
Voting, news, People screen, Excel import and export, statements, in-app privacy page, document storage, notifications.

## Note
Loans need a member to have been paying savings for a year, per the Bye-Laws, so test loans with ledger entries dated a year back.
