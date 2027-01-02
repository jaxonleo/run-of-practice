import { describe, it, expect, vi } from 'vitest'
import { render, screen, fireEvent } from '@testing-library/react'
import CopyPlanStep from './CopyPlanStep.jsx'

const activities = [
  { id: 'a', type: 'activity', name: 'Layups', duration: 10 },
  { id: 'b', type: 'activity', name: 'Shell Drill', duration: 12 },
]

describe('CopyPlanStep', () => {
  it('starts with everything selected, and counts what is left when some is not', () => {
    const onCopy = vi.fn()
    render(<CopyPlanStep title="Tuesday" activities={activities} onCopy={onCopy} onBack={() => {}} onCancel={() => {}} />)
    fireEvent.click(screen.getByText('Copy all'))
    expect(onCopy).toHaveBeenLastCalledWith(activities, true)

    fireEvent.click(screen.getByLabelText(/Layups/))
    fireEvent.click(screen.getByText('Copy 1 drill'))
    expect(onCopy).toHaveBeenLastCalledWith([activities[1]], false)

    fireEvent.click(screen.getByLabelText(/Shell Drill/))
    expect(screen.getByText('Nothing selected')).toBeDisabled()
  })
})
