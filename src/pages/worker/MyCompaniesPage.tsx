import React from 'react';
import { PageShell, PageHeader } from '@/components/layout/PageShell';
import MyCompaniesCard from '@/components/companies/MyCompaniesCard';

// /my-companies — worker onboarding destination + re-openable editor for
// the "Add your companies" checklist step (C2-1). This is the worker's
// own list, not a catalog browse page.
const MyCompaniesPage: React.FC = () => (
  <PageShell width="content">
    <PageHeader
      className="mb-6"
      title="My companies"
      subtitle="The companies you work with — rates, contacts, and invoice settings stay private to you."
    />
    <MyCompaniesCard />
  </PageShell>
);

export default MyCompaniesPage;
